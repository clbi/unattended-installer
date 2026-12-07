#Requires -Version 5.1
<#
.SYNOPSIS
    Tries a config in a Hyper-V virtual machine before you use it on real
    hardware. Works for Windows and Ubuntu.
.DESCRIPTION
    1. Makes a virtual "USB stick" (a 16 GB VHDX) and builds it with
       New-WindowsUsb.ps1 or New-UbuntuUsb.ps1, exactly like a real stick.
    2. Creates a Generation 2 VM (UEFI, Secure Boot, TPM for Windows 11) with
       an empty 64 GB system disk and the stick, and boots from the stick.
    3. Opens the VM's console so you can watch the install.

    The system disk is attached first, so for Windows it is disk 0 (the
    disk.id that disk.wipe erases). For Ubuntu, disk.wipe picks the largest
    disk, which is also the system disk.

    When the install is done, turn the VM off and run the script again with
    -CollectReceipts: it copies the install receipts (and the installer logs
    if the install failed) from the virtual stick to the VM folder.

    Needs Windows 10/11 Pro or Enterprise with Hyper-V enabled, and an
    elevated PowerShell.
.EXAMPLE
    .\tests\vm\Start-HyperVTest.ps1 -Os windows -IsoPath D:\Win11_Swedish_x64.iso -ConfigPath .\config\windows.json
.EXAMPLE
    .\tests\vm\Start-HyperVTest.ps1 -Os ubuntu -IsoPath D:\ubuntu-24.04.3-live-server-amd64.iso -ConfigPath .\config\ubuntu.json
.EXAMPLE
    Stop-VM OnOffBoarder-windows -TurnOff; .\tests\vm\Start-HyperVTest.ps1 -Os windows -CollectReceipts
.EXAMPLE
    .\tests\vm\Start-HyperVTest.ps1 -Os windows -Remove
#>
[CmdletBinding(DefaultParameterSetName = 'Create')]
param(
    [Parameter(Mandatory)]
    [ValidateSet('windows', 'ubuntu')]
    [string]$Os,

    [Parameter(Mandatory, ParameterSetName = 'Create')]
    [string]$IsoPath,

    [Parameter(ParameterSetName = 'Create')]
    [string]$ConfigPath,

    [Parameter(ParameterSetName = 'Create')]
    [securestring]$Password,

    [string]$VmName = "OnOffBoarder-$Os",

    # Folder for the VM and its disks. Default: Hyper-V's default VM folder.
    [string]$Path,

    [Parameter(ParameterSetName = 'Create')]
    [string]$SwitchName = 'Default Switch',

    [Parameter(ParameterSetName = 'Create')]
    [long]$MemoryBytes = 4GB,

    [Parameter(ParameterSetName = 'Create')]
    [int]$ProcessorCount = 2,

    [Parameter(ParameterSetName = 'Create')]
    [long]$DiskBytes = 64GB,

    # Replace a VM with the same name.
    [Parameter(ParameterSetName = 'Create')]
    [switch]$Force,

    # Do not open the VM console.
    [Parameter(ParameterSetName = 'Create')]
    [switch]$NoConsole,

    [Parameter(Mandatory, ParameterSetName = 'Collect')]
    [switch]$CollectReceipts,

    [Parameter(Mandatory, ParameterSetName = 'Remove')]
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

if ([System.Environment]::OSVersion.Platform -ne 'Win32NT') {
    throw 'Hyper-V tests only run on Windows. On Linux, use tests/vm/Start-QemuTest.ps1 (Ubuntu only).'
}
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this in an elevated PowerShell (Run as administrator).'
}
if (-not (Get-Module -ListAvailable -Name Hyper-V)) {
    throw 'The Hyper-V PowerShell module is missing. Enable Hyper-V: Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All'
}
Import-Module Hyper-V

if (-not $Path) { $Path = (Get-VMHost).VirtualMachinePath }
$vmFolder = Join-Path $Path $VmName
$stickPath = Join-Path $vmFolder 'stick.vhdx'
$systemPath = Join-Path $vmFolder 'system.vhdx'

function Remove-TestVm {
    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if ($vm) {
        if ($vm.State -ne 'Off') { Stop-VM -VM $vm -TurnOff -Force }
        Remove-VM -VM $vm -Force
    }
    foreach ($vhd in $stickPath, $systemPath) {
        if (Test-Path -LiteralPath $vhd) {
            Dismount-VHD -Path $vhd -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $vhd -Force
        }
    }
}

if ($Remove) {
    Remove-TestVm
    Write-Host "Removed VM $VmName and its disks. Receipts in $vmFolder\receipts are kept."
    return
}

if ($CollectReceipts) {
    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if ($vm -and $vm.State -ne 'Off') { throw "Turn the VM off first: Stop-VM $VmName -TurnOff" }
    if (-not (Test-Path -LiteralPath $stickPath)) { throw "No virtual stick at $stickPath." }
    $disk = Mount-VHD -Path $stickPath -ReadOnly -Passthru | Get-Disk
    try {
        $part = Get-Partition -DiskNumber $disk.Number | Where-Object { $_.Type -ne 'Reserved' } | Select-Object -First 1
        if (-not $part.DriveLetter) { $part | Add-PartitionAccessPath -AssignDriveLetter; $part = Get-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber }
        $src = "$($part.DriveLetter):\receipts"
        $dst = Join-Path $vmFolder 'receipts'
        if (-not (Test-Path -LiteralPath $src)) {
            Write-Warning 'The stick has no receipts yet. Is the install finished (Windows: after the first logon and the updates)?'
            return
        }
        New-Item -ItemType Directory -Path $dst -Force | Out-Null
        Copy-Item -Path "$src\*" -Destination $dst -Force
        Write-Host "Copied receipts to $dst"
        Get-ChildItem -LiteralPath $dst -Filter '*.txt' | ForEach-Object { Write-Host "`n--- $($_.Name)"; Get-Content -LiteralPath $_.FullName | Write-Host }
    }
    finally {
        Dismount-VHD -Path $stickPath
    }
    return
}

# ------------------------------------------------------------------ create
if (-not $ConfigPath) { $ConfigPath = Join-Path (Join-Path $repoRoot 'config') "$Os.json" }
$IsoPath = (Resolve-Path -LiteralPath $IsoPath).Path
$ConfigPath = (Resolve-Path -LiteralPath $ConfigPath).Path

if (Get-VM -Name $VmName -ErrorAction SilentlyContinue) {
    if (-not $Force) { throw "VM $VmName already exists. Use -Force to replace it, or -Remove." }
    Remove-TestVm
}
New-Item -ItemType Directory -Path $vmFolder -Force | Out-Null

$cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($Os -eq 'windows' -and $cfg.PSObject.Properties['disk'] -and $cfg.disk.PSObject.Properties['wipe'] -and $cfg.disk.wipe) {
    $id = 0
    if ($cfg.disk.PSObject.Properties['id']) { $id = [int]$cfg.disk.id }
    if ($id -ne 0) { Write-Warning "disk.id is $id, but in this VM the system disk is disk 0. Setup will erase the virtual stick instead. Use a copy of the config with disk.id 0." }
}

Write-Host "Building the virtual stick $stickPath..."
New-VHD -Path $stickPath -SizeBytes 16GB -Dynamic | Out-Null
$disk = Mount-VHD -Path $stickPath -Passthru | Get-Disk
try {
    $creator = Join-Path (Join-Path $repoRoot $Os) $(if ($Os -eq 'windows') { 'New-WindowsUsb.ps1' } else { 'New-UbuntuUsb.ps1' })
    $creatorArgs = @{
        IsoPath         = $IsoPath
        DiskNumber      = $disk.Number
        ConfigPath      = $ConfigPath
        AllowNonUsbDisk = $true
        Confirm         = $false
    }
    if ($PSBoundParameters.ContainsKey('Password')) { $creatorArgs.Password = $Password }
    & $creator @creatorArgs
}
finally {
    Dismount-VHD -Path $stickPath
}

Write-Host "Creating VM $VmName..."
New-VHD -Path $systemPath -SizeBytes $DiskBytes -Dynamic | Out-Null
$vmArgs = @{ Name = $VmName; Generation = 2; MemoryStartupBytes = $MemoryBytes; Path = $Path; NoVHD = $true }
if (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue) { $vmArgs.SwitchName = $SwitchName }
else { Write-Warning "No virtual switch '$SwitchName': the VM has no network, so apps and updates will fail. Pass -SwitchName." }
$vm = New-VM @vmArgs
Set-VMProcessor -VM $vm -Count $ProcessorCount
Set-VMMemory -VM $vm -DynamicMemoryEnabled $false
Set-VM -VM $vm -AutomaticCheckpointsEnabled $false
# System disk first (Windows disk 0), then the stick.
Add-VMHardDiskDrive -VM $vm -ControllerType SCSI -ControllerNumber 0 -ControllerLocation 0 -Path $systemPath
$stickDrive = Add-VMHardDiskDrive -VM $vm -ControllerType SCSI -ControllerNumber 0 -ControllerLocation 1 -Path $stickPath -Passthru

if ($Os -eq 'windows') {
    Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate MicrosoftWindows
    try {
        Set-VMKeyProtector -VM $vm -NewLocalKeyProtector
        Enable-VMTPM -VM $vm
    }
    catch { Write-Warning "Could not add a virtual TPM ($($_.Exception.Message)). Windows 11 needs one unless bypassHardwareChecks is true." }
}
else {
    Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate MicrosoftUEFICertificateAuthority
}
Set-VMFirmware -VM $vm -FirstBootDevice $stickDrive

Start-VM -VM $vm
Write-Host "Started $VmName. The installer adds its own boot entry, so later restarts boot the system disk."
Write-Host "If the VM keeps starting the installer, remove the stick: Get-VMHardDiskDrive $VmName -ControllerLocation 1 | Remove-VMHardDiskDrive"
Write-Host "When it is done: Stop-VM $VmName -TurnOff; .\tests\vm\Start-HyperVTest.ps1 -Os $Os -VmName $VmName -CollectReceipts"
if (-not $NoConsole) { Start-Process vmconnect.exe -ArgumentList 'localhost', $VmName }
