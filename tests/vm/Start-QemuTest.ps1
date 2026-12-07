#Requires -Version 7.0
<#
.SYNOPSIS
    Tries an Ubuntu config in a QEMU virtual machine on Linux, from ISO to
    install receipt, without a USB stick.
.DESCRIPTION
    1. Generates autoinstall.yaml from the config (New-UbuntuUsb.ps1 folder mode).
    2. Puts it on a small "CIDATA" seed disk, which the Ubuntu installer reads
       through cloud-init. The seed disk also carries onoffboarder-stick.json,
       so the install saves its receipt there, like on a real stick.
    3. Boots the ISO's kernel in QEMU with UEFI (OVMF) and installs to an
       empty disk image. QEMU exits when the installer reboots.
    4. Prints the receipt from the seed disk (or the installer logs if the
       install failed).
    5. With -Boot, starts the installed system afterwards.

    With disk.wipe false, the installer asks "Continue with autoinstall?"
    in the VM window; type yes. Offline .deb packages are not used here.

    Needs: sudo apt install qemu-system-x86 qemu-utils ovmf xorriso dosfstools mtools
    and /dev/kvm (otherwise it works, but slowly).
.EXAMPLE
    ./tests/vm/Start-QemuTest.ps1 -IsoPath ~/ubuntu-24.04.3-live-server-amd64.iso -ConfigPath ./config/ubuntu.json
.EXAMPLE
    ./tests/vm/Start-QemuTest.ps1 -IsoPath ~/ubuntu-24.04.3-live-server-amd64.iso -Headless -Boot
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$IsoPath,
    [string]$ConfigPath,
    [securestring]$Password,
    # Work folder for the disk images and results.
    [string]$WorkPath = (Join-Path (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'vm-test') 'ubuntu'),
    [int]$MemoryMB = 4096,
    [int]$Cpus = 2,
    [int]$DiskGB = 40,
    # No window: the console goes to this terminal (serial).
    [switch]$Headless,
    # Start the installed system after the install.
    [switch]$Boot,
    # Keep the existing disk image (only boot it, with -Boot).
    [switch]$SkipInstall
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $IsLinux) { throw 'This test runs on Linux. On Windows, use tests/vm/Start-HyperVTest.ps1.' }

function Assert-Tool([string]$Name, [string]$Package) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) { throw "Missing $Name. Install it: sudo apt install $Package" }
}
function Invoke-Tool {
    param([string]$Name, [string[]]$Arguments)
    & $Name @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Name failed with exit code $LASTEXITCODE" }
}
Assert-Tool qemu-system-x86_64 qemu-system-x86
Assert-Tool qemu-img qemu-utils
Assert-Tool xorriso xorriso
Assert-Tool mkfs.vfat dosfstools
Assert-Tool mcopy mtools

$ovmf = @('/usr/share/ovmf/OVMF.fd', '/usr/share/OVMF/OVMF.fd', '/usr/share/qemu/OVMF.fd') | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $ovmf) { throw 'No UEFI firmware (OVMF.fd) found. Install it: sudo apt install ovmf' }

New-Item -ItemType Directory -Path $WorkPath -Force | Out-Null
$diskImg = Join-Path $WorkPath 'system.qcow2'
$seedImg = Join-Path $WorkPath 'seed.img'

$qemuBase = @('-machine', 'q35', '-m', "$MemoryMB", '-smp', "$Cpus", '-bios', $ovmf,
    '-drive', "file=$diskImg,if=virtio,format=qcow2",
    '-nic', 'user,model=virtio-net-pci')
if (Test-Path /dev/kvm) { $qemuBase += @('-enable-kvm', '-cpu', 'host') }
else { Write-Warning 'No /dev/kvm: the VM runs without hardware acceleration and the install takes hours.' }
if ($Headless) { $qemuBase += @('-display', 'none', '-serial', 'mon:stdio') }

if (-not $SkipInstall) {
    if (-not $ConfigPath) { $ConfigPath = Join-Path (Join-Path $repoRoot 'config') 'ubuntu.json' }
    $IsoPath = (Resolve-Path -LiteralPath $IsoPath).Path

    # 1. autoinstall.yaml
    $payload = Join-Path $WorkPath 'payload'
    Remove-Item -LiteralPath $payload -Recurse -Force -ErrorAction SilentlyContinue
    $creatorArgs = @{ ConfigPath = $ConfigPath; OutputPath = $payload }
    if ($PSBoundParameters.ContainsKey('Password')) { $creatorArgs.Password = $Password }
    & (Join-Path (Join-Path $repoRoot 'ubuntu') 'New-UbuntuUsb.ps1') @creatorArgs
    $yaml = Get-Content -LiteralPath (Join-Path $payload 'autoinstall.yaml') -Raw
    $wipe = $false
    $cfg = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    if ($cfg.PSObject.Properties['disk'] -and $cfg.disk.PSObject.Properties['wipe']) { $wipe = [bool]$cfg.disk.wipe }

    # 2. CIDATA seed disk: cloud-init user-data with the autoinstall section.
    $seedDir = Join-Path $WorkPath 'seed'
    Remove-Item -LiteralPath $seedDir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $seedDir | Out-Null
    $indented = ($yaml -split "`n" | ForEach-Object { if ($_) { "  $_" } else { $_ } }) -join "`n"
    [IO.File]::WriteAllText((Join-Path $seedDir 'user-data'), "#cloud-config`nautoinstall:`n$indented")
    [IO.File]::WriteAllText((Join-Path $seedDir 'meta-data'), "instance-id: onoffboarder-test`n")
    Copy-Item -LiteralPath (Join-Path $payload 'onoffboarder-stick.json') -Destination $seedDir
    Remove-Item -LiteralPath $seedImg -Force -ErrorAction SilentlyContinue
    Invoke-Tool mkfs.vfat @('-C', '-n', 'CIDATA', $seedImg, '65536')
    Invoke-Tool mcopy @('-i', $seedImg, (Join-Path $seedDir 'user-data'), (Join-Path $seedDir 'meta-data'), (Join-Path $seedDir 'onoffboarder-stick.json'), '::')

    # 3. Kernel and initrd from the ISO, so we can pass "autoinstall" on the kernel line.
    $kernel = Join-Path $WorkPath 'vmlinuz'
    $initrd = Join-Path $WorkPath 'initrd'
    Invoke-Tool xorriso @('-osirrox', 'on', '-indev', $IsoPath, '-extract', '/casper/vmlinuz', $kernel, '-extract', '/casper/initrd', $initrd)

    Remove-Item -LiteralPath $diskImg -Force -ErrorAction SilentlyContinue
    Invoke-Tool qemu-img @('create', '-f', 'qcow2', $diskImg, "$($DiskGB)G")

    $append = @()
    if ($wipe) { $append += 'autoinstall' }
    if ($Headless) { $append += 'console=ttyS0,115200' }
    $append += '---'
    $qemuArgs = $qemuBase + @('-cdrom', $IsoPath,
        '-drive', "file=$seedImg,if=virtio,format=raw",
        '-kernel', $kernel, '-initrd', $initrd, '-append', ($append -join ' '),
        '-no-reboot')
    Write-Host "Installing in QEMU (log of the run: $WorkPath). QEMU exits when the installer reboots."
    if (-not $wipe) { Write-Host 'disk.wipe is false: type "yes" in the VM when it asks "Continue with autoinstall?".' }
    & qemu-system-x86_64 @qemuArgs
    if ($LASTEXITCODE -ne 0) { throw "QEMU failed with exit code $LASTEXITCODE" }

    # 4. Receipt (or installer logs) from the seed disk.
    $results = Join-Path $WorkPath 'receipts'
    Remove-Item -LiteralPath $results -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $results | Out-Null
    & mcopy -s -n -i $seedImg '::receipts/*' $results 2>$null
    $files = @(Get-ChildItem -LiteralPath $results -File)
    if ($files.Count -eq 0) {
        Write-Warning 'No receipt on the seed disk. The install may have stopped early; boot the disk with -SkipInstall -Boot and look in /var/log/installer.'
    }
    foreach ($f in $files) {
        if ($f.Name -like '*receipt.txt') { Write-Host "`n--- $($f.Name)"; Get-Content -LiteralPath $f.FullName | Write-Host }
        elseif ($f.Name -like '*installer-logs.tar.gz') { Write-Warning "The install FAILED. Installer logs: $($f.FullName)" }
    }
}

if ($Boot) {
    if (-not (Test-Path -LiteralPath $diskImg)) { throw "No installed disk at $diskImg." }
    Write-Host 'Booting the installed system. Close the window (or press Ctrl+A X when headless) to stop.'
    & qemu-system-x86_64 @qemuBase
}
