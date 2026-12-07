#Requires -Version 5.1
<#
.SYNOPSIS
    Creates a bootable USB stick that installs Windows unattended and then
    installs the apps listed in your config with winget, then Windows updates.

.DESCRIPTION
    Two modes:

    USB mode (needs an elevated PowerShell on Windows):
        Erases the chosen USB disk, makes one FAT32 partition, copies the
        Windows ISO onto it (splitting install.wim if it is over 4 GB), and
        writes autounattend.xml plus the first-logon app installer.

    Folder mode (-OutputPath, works anywhere):
        Only writes autounattend.xml and the app installer to a folder, so you
        can inspect them or copy them onto media made with another tool.

.EXAMPLE
    Get-Disk | Where-Object BusType -eq USB      # find the disk number
    .\New-WindowsUsb.ps1 -IsoPath D:\Win11_24H2_Swedish_x64.iso -DiskNumber 2 -ConfigPath ..\config\windows.json

.EXAMPLE
    .\New-WindowsUsb.ps1 -ConfigPath ..\config\windows.json -OutputPath .\out
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'Usb')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Usb')]
    [string]$IsoPath,

    [Parameter(Mandatory, ParameterSetName = 'Usb')]
    [int]$DiskNumber,

    [Parameter(Mandatory, ParameterSetName = 'Folder')]
    [string]$OutputPath,

    [string]$ConfigPath = (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'config') 'windows.json'),

    # Password for the local account. If omitted and the config has none, you are prompted.
    [securestring]$Password,

    [string]$Label = 'ONOFFWIN',

    # Allow a disk that does not report BusType USB (some USB SSDs report SCSI/NVMe).
    [Parameter(ParameterSetName = 'Usb')]
    [switch]$AllowNonUsbDisk
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'OnOffBoarder.Windows.psm1') -Force

$config = Read-OnOffBoarderConfig -Path $ConfigPath
Write-Host "Config: $ConfigPath ($(@($config.apps).Count) apps)"
$offline = @(Get-OfflineUpdatePackages -Config $config)
if ($config.updates.windowsUpdate) { Write-Host "Windows Update: runs at first logon (up to $($config.updates.maxRounds) rounds)" }
else { Write-Host 'Windows Update: off (updates.windowsUpdate is false)' }
if ($offline.Count -gt 0) {
    $mb = [math]::Round((($offline | Measure-Object Length -Sum).Sum) / 1MB)
    Write-Host "Offline update packages: $($offline.Count) ($mb MB) from $($config.updates.offlinePackagesPath)"
}
elseif ($config.updates.offlinePackagesPath) {
    Write-Warning "updates.offlinePackagesPath has no .msu or .cab files: $($config.updates.offlinePackagesPath)"
}
if ($config.disk.wipe) {
    Write-Warning "disk.wipe is true: the USB will ERASE disk $($config.disk.id) of every PC it boots, without asking."
}

$payloadArgs = @{ Config = $config }
if ($PSBoundParameters.ContainsKey('Password')) {
    $payloadArgs.Password = $Password
}
elseif ([string]::IsNullOrEmpty($config.account.password)) {
    $payloadArgs.Password = Read-Host -AsSecureString "Password for local account '$($config.account.name)' (empty = no password)"
}

if ($PSCmdlet.ParameterSetName -eq 'Folder') {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
    $oem = Write-OnOffBoarderPayload @payloadArgs -Destination $OutputPath
    Write-Host "Wrote $(Join-Path $OutputPath 'autounattend.xml') and $oem"
    return
}

# ---------------------------------------------------------------- USB mode
$onWindows = [System.Environment]::OSVersion.Platform -eq 'Win32NT'
if (-not $onWindows) { throw 'USB mode only works on Windows. Use -OutputPath on other systems.' }

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'USB mode needs an elevated PowerShell (Run as administrator).'
}

$IsoPath = (Resolve-Path -LiteralPath $IsoPath).Path
$disk = Get-Disk -Number $DiskNumber
if ($disk.IsBoot -or $disk.IsSystem) {
    throw "Disk $DiskNumber is a system or boot disk. Refusing to touch it."
}
if ($disk.BusType -ne 'USB' -and -not $AllowNonUsbDisk) {
    throw "Disk $DiskNumber ($($disk.FriendlyName)) has BusType '$($disk.BusType)', not USB. Use -AllowNonUsbDisk if you are sure."
}

# FAT32 cannot hold files of 4 GB or more. Check before erasing anything.
$tooBig = @($offline | Where-Object { $_.Length -ge 4GB })
if ($tooBig.Count -gt 0) {
    throw "Offline update packages of 4 GB or more do not fit on a FAT32 stick: $(($tooBig.Name) -join ', ')"
}

$sizeGb = [math]::Round($disk.Size / 1GB, 1)
$target = "disk $DiskNumber '$($disk.FriendlyName)' ($sizeGb GB)"
if (-not $PSCmdlet.ShouldProcess($target, 'ERASE ALL DATA and write Windows installer')) { return }

$mounted = $null
try {
    Write-Host "Preparing $target..."
    if ($disk.PartitionStyle -ne 'RAW') {
        Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false
    }
    Initialize-Disk -Number $DiskNumber -PartitionStyle GPT
    # Windows can only format FAT32 up to 32 GB. UEFI firmware needs FAT32 to boot.
    $partArgs = @{ DiskNumber = $DiskNumber; AssignDriveLetter = $true }
    if ($disk.Size -gt 32GB) { $partArgs.Size = 32GB } else { $partArgs.UseMaximumSize = $true }
    $partition = New-Partition @partArgs
    $volume = Format-Volume -Partition $partition -FileSystem FAT32 -NewFileSystemLabel $Label -Confirm:$false
    $usbRoot = "$($volume.DriveLetter):\"

    Write-Host "Mounting $IsoPath..."
    $mounted = Mount-DiskImage -ImagePath $IsoPath -PassThru
    $isoLetter = ($mounted | Get-Volume).DriveLetter
    $isoRoot = "$($isoLetter):\"

    Write-Host "Copying files to $usbRoot (this takes a while)..."
    & robocopy.exe $isoRoot $usbRoot /E /R:1 /W:1 /XF install.wim /NFL /NDL /NJH /NJS /NP | Out-Host
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE" }

    $wim = Join-Path $isoRoot 'sources\install.wim'
    if (Test-Path -LiteralPath $wim) {
        if ((Get-Item -LiteralPath $wim).Length -ge 4GB) {
            Write-Host 'install.wim is over 4 GB, splitting it for FAT32...'
            & dism.exe /Split-Image "/ImageFile:$wim" "/SWMFile:$(Join-Path $usbRoot 'sources\install.swm')" /FileSize:3800 | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "dism /Split-Image failed with exit code $LASTEXITCODE" }
        }
        else {
            Copy-Item -LiteralPath $wim -Destination (Join-Path $usbRoot 'sources\install.wim')
        }
    }

    $oem = Write-OnOffBoarderPayload @payloadArgs -Destination $usbRoot
    Write-Host "Wrote autounattend.xml and $oem"
    Write-Host "Done. Boot the PC from the USB stick ($usbRoot) in UEFI mode."
}
finally {
    if ($mounted) { Dismount-DiskImage -ImagePath $IsoPath | Out-Null }
}
