#Requires -Version 5.1
<#
.SYNOPSIS
    Creates a bootable USB stick that installs Fedora, RHEL, Rocky Linux or
    AlmaLinux unattended with a Kickstart file, together with the dnf packages
    and Flatpak apps listed in your config.

.DESCRIPTION
    Four modes:

    Validate mode (-Validate, works anywhere):
        Checks the config against schemas/rhel.schema.json (catches typos in
        key names), checks every value, and looks up Flatpak apps on Flathub.
        Changes nothing. Exit code 0 = ready, 1 = errors.

    USB mode on Windows (-DiskNumber, elevated PowerShell):
    USB mode on Linux   (-Device, pwsh run as root):
        Erases the chosen USB disk, makes one FAT32 partition (MBR), copies the
        ISO onto it, writes ks.cfg to the root and points the boot menus at it
        (inst.ks=hd:LABEL=<label>:/ks.cfg). UEFI boot works out of the box.
        BIOS (legacy) boot needs syslinux: on Linux it is used when installed
        (sudo dnf/apt install syslinux); on Windows pass -SyslinuxPath.

    Folder mode / dry run (-OutputPath, works anywhere):
        Only writes ks.cfg and syslinux/syslinux.cfg to a folder, so you can
        inspect them, test them in a VM, or copy them onto other media.

    Use a DVD or netinstall ISO (it has images/install.img), not a Live ISO.

    With disk.wipe false (the default) the installer stops at Installation
    Destination so you choose the disk. With disk.wipe true it erases every
    disk of any PC it boots (except the stick itself) without asking.

.EXAMPLE
    Get-Disk | Where-Object BusType -eq USB      # find the disk number
    .\New-RhelUsb.ps1 -IsoPath D:\Rocky-9.5-x86_64-dvd.iso -DiskNumber 2 -ConfigPath ..\config\rhel.json -SyslinuxPath C:\Tools\syslinux\bios\win64\syslinux64.exe

.EXAMPLE
    lsblk -o NAME,TRAN,SIZE,MODEL               # find the device
    sudo pwsh ./rhel/New-RhelUsb.ps1 -IsoPath ~/Fedora-Server-dvd-x86_64-41-1.4.iso -Device /dev/sdb -ConfigPath ./config/rhel.json

.EXAMPLE
    ./rhel/New-RhelUsb.ps1 -ConfigPath ./config/rhel.json -OutputPath ./out

.EXAMPLE
    ./rhel/New-RhelUsb.ps1 -Validate -ConfigPath ./config/rhel.json
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'Usb')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Usb')]
    [Parameter(Mandatory, ParameterSetName = 'LinuxUsb')]
    [string]$IsoPath,

    # Windows disk number (Get-Disk).
    [Parameter(Mandatory, ParameterSetName = 'Usb')]
    [int]$DiskNumber,

    # Linux block device, for example /dev/sdb.
    [Parameter(Mandatory, ParameterSetName = 'LinuxUsb')]
    [ValidatePattern('^/dev/[A-Za-z0-9]+$')]
    [string]$Device,

    [Parameter(Mandatory, ParameterSetName = 'Folder')]
    [string]$OutputPath,

    # Only check the config (schema, values, Flatpak apps), then stop.
    [Parameter(Mandatory, ParameterSetName = 'Validate')]
    [switch]$Validate,

    # With -Validate: do not look up Flatpak apps online.
    [Parameter(ParameterSetName = 'Validate')]
    [switch]$SkipOnlineChecks,

    [string]$ConfigPath = (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'config') 'rhel.json'),

    # Password for the local account. If omitted and the config has none, you are prompted.
    [securestring]$Password,

    [ValidatePattern('^[A-Z0-9_]{1,11}$')]
    [string]$Label = 'ONOFFRHEL',

    # Windows only: syslinux64.exe (or syslinux.exe) from syslinux 6, for BIOS boot.
    [Parameter(ParameterSetName = 'Usb')]
    [string]$SyslinuxPath,

    # Allow a disk that does not report a USB bus (some USB SSDs report SCSI/NVMe).
    [Parameter(ParameterSetName = 'Usb')]
    [Parameter(ParameterSetName = 'LinuxUsb')]
    [switch]$AllowNonUsbDisk
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'OnOffBoarder.Rhel.psm1') -Force
Import-Module (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'common') 'OnOffBoarder.Common.psm1') -Force

if ($Validate) {
    $errors = New-Object System.Collections.Generic.List[string]
    $warnings = New-Object System.Collections.Generic.List[string]
    $info = New-Object System.Collections.Generic.List[string]
    $raw = $null
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        $errors.Add("Config file not found: $ConfigPath")
    }
    else {
        try { $raw = Read-JsonFile -Path $ConfigPath; $info.Add('valid JSON') }
        catch { $errors.Add("Not valid JSON: $($_.Exception.Message)") }
    }
    if ($null -ne $raw) {
        $schema = Read-JsonFile -Path (Get-OnOffBoarderSchemaPath -Os rhel)
        $schemaErrors = @(Test-OnOffBoarderSchema -InputObject $raw -Schema $schema)
        foreach ($e in $schemaErrors) { $errors.Add($e) }
        if ($schemaErrors.Count -eq 0) { $info.Add('matches schemas/rhel.schema.json') }

        $config = $null
        try { $config = Read-RhelConfig -Path $ConfigPath }
        catch {
            foreach ($line in ($_.Exception.Message -split "`n")) {
                $line = $line.Trim().TrimStart('-').Trim()
                if ($line -and $line -notlike 'Invalid OnOffBoarder RHEL config*' -and -not $errors.Contains($line)) { $errors.Add($line) }
            }
        }
        if ($config) {
            $info.Add("$(@($config.apps).Count) app(s), updates during install: $($config.updates.level), automatic afterwards: $($config.updates.automatic)")
            if ($config.account.password) {
                $warnings.Add('account.password is in plain text in the config. Use account.passwordHash (tools/New-PasswordHash.ps1), account.passwordFile, or type it when you build.')
            }
            if ($config.account.passwordFile) {
                try { $null = Read-PasswordFile -Path $config.account.passwordFile; $info.Add('account.passwordFile can be decrypted') }
                catch { $errors.Add($_.Exception.Message) }
            }
            if ($config.disk.wipe) {
                $warnings.Add('disk.wipe is true: the stick erases every disk of every PC it boots (except itself), without asking. Label it.')
            }
            if ($config.disk.layout -eq 'btrfs') {
                $warnings.Add('disk.layout btrfs only works on Fedora. RHEL, Rocky and Alma need lvm or plain.')
            }
            if ($config.ssh.allowPassword) {
                $warnings.Add('ssh.allowPassword is true: anyone who can reach the PC can try to guess the password over SSH.')
            }
            if ($config.updates.offlinePackagesPath -and @(Get-OfflineRpmPackages -Config $config).Count -eq 0) {
                $warnings.Add("updates.offlinePackagesPath has no .rpm files: $($config.updates.offlinePackagesPath)")
            }
            $dnfCount = @($config.apps | Where-Object { $_.source -eq 'dnf' }).Count
            if ($dnfCount -gt 0) {
                $info.Add("$dnfCount dnf package(s) and group(s) not checked online (they depend on the release; check with dnf info <name>)")
            }
            $flatpaks = @($config.apps | Where-Object { $_.source -eq 'flatpak' })
            if ($SkipOnlineChecks) {
                if ($flatpaks.Count -gt 0) { $info.Add('Flatpak apps not checked online (-SkipOnlineChecks)') }
            }
            else {
                foreach ($app in $flatpaks) {
                    switch (Test-FlatpakAppId -Id $app.id) {
                        'found' { $info.Add("Flatpak $($app.id) exists on Flathub") }
                        'not-found' { $errors.Add("apps: Flatpak '$($app.id)' was not found on Flathub. Check the id on https://flathub.org") }
                        default { $warnings.Add("apps: could not check Flatpak '$($app.id)' online.") }
                    }
                }
            }
        }
    }
    exit (Write-ValidationReport -ConfigPath $ConfigPath -Errors $errors.ToArray() -Warnings $warnings.ToArray() -Info $info.ToArray())
}

$config = Read-RhelConfig -Path $ConfigPath
Write-Host (Format-OnOffBoarderBuildInfo (Get-OnOffBoarderBuildInfo -Os rhel -ConfigPath $ConfigPath))
Write-Host "Config: $ConfigPath ($(@($config.apps).Count) apps)"
Write-Host "Updates during install: $($config.updates.level) (automatic afterwards: $($config.updates.automatic))"
$rpms = @(Get-OfflineRpmPackages -Config $config)
if ($rpms.Count -gt 0) {
    Write-Host "Offline .rpm packages: $($rpms.Count) from $($config.updates.offlinePackagesPath)"
}
elseif ($config.updates.offlinePackagesPath) {
    Write-Warning "updates.offlinePackagesPath has no .rpm files: $($config.updates.offlinePackagesPath)"
}
if ($config.disk.wipe) {
    Write-Warning 'disk.wipe is true: the USB will ERASE every disk of every PC it boots, without asking.'
}
if ($config.account.password) {
    Write-Warning 'account.password is in plain text in the config file. Use account.passwordHash (tools/New-PasswordHash.ps1) or type it when you build.'
}

$payloadArgs = @{ Config = $config; Label = $Label }
if ($PSBoundParameters.ContainsKey('Password')) {
    $payloadArgs.Password = $Password
}
elseif ($config.account.passwordFile) {
    $payloadArgs.Password = Read-PasswordFile -Path $config.account.passwordFile
}
elseif (-not $config.account.password -and -not $config.account.passwordHash) {
    $payloadArgs.Password = Read-Host -AsSecureString "Password for local account '$($config.account.name)'"
}

if ($PSCmdlet.ParameterSetName -eq 'Folder') {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
    $ks = Write-RhelPayload @payloadArgs -Destination $OutputPath
    Write-Host "Wrote $ks"
    Write-Host "Copy it to the root of a stick labelled $Label and add these kernel arguments to the boot entry:"
    Write-Host "  $(Get-KickstartBootArgs -Label $Label)"
    if ($rpms.Count -gt 0) {
        Write-Host 'Copy the onoffboarder folder (offline .rpm packages) to the root of the stick too.'
    }
    return
}

function Assert-RhelIso {
    param([string]$Root, [string]$Iso)
    $kernel = Join-Path (Join-Path (Join-Path $Root 'images') 'pxeboot') 'vmlinuz'
    if (-not (Test-Path -LiteralPath $kernel)) {
        throw "$Iso does not look like a Fedora/RHEL-family ISO (no images/pxeboot/vmlinuz)."
    }
    if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $Root 'images') 'install.img'))) {
        throw "$Iso has no images/install.img. Kickstart needs a DVD or netinstall ISO, not a Live ISO."
    }
    $big = @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force | Where-Object { $_.Length -ge 4GB })
    if ($big.Count -gt 0) {
        throw "These files in the ISO are 4 GB or larger and do not fit on FAT32: $($big.FullName -join ', ')"
    }
}

$IsoPath = (Resolve-Path -LiteralPath $IsoPath).Path

# ---------------------------------------------------------------- Windows USB mode
if ($PSCmdlet.ParameterSetName -eq 'Usb') {
    $onWindows = [System.Environment]::OSVersion.Platform -eq 'Win32NT'
    if (-not $onWindows) { throw '-DiskNumber only works on Windows. Use -Device on Linux, or -OutputPath.' }

    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'USB mode needs an elevated PowerShell (Run as administrator).'
    }
    if ($SyslinuxPath -and -not (Test-Path -LiteralPath $SyslinuxPath -PathType Leaf)) {
        throw "SyslinuxPath not found: $SyslinuxPath"
    }

    $disk = Get-Disk -Number $DiskNumber
    if ($disk.IsBoot -or $disk.IsSystem) {
        throw "Disk $DiskNumber is a system or boot disk. Refusing to touch it."
    }
    if ($disk.BusType -ne 'USB' -and -not $AllowNonUsbDisk) {
        throw "Disk $DiskNumber ($($disk.FriendlyName)) has BusType '$($disk.BusType)', not USB. Use -AllowNonUsbDisk if you are sure."
    }

    $sizeGb = [math]::Round($disk.Size / 1GB, 1)
    $target = "disk $DiskNumber '$($disk.FriendlyName)' ($sizeGb GB)"
    if (-not $PSCmdlet.ShouldProcess($target, 'ERASE ALL DATA and write Kickstart installer')) { return }

    $mounted = $null
    try {
        Write-Host "Mounting $IsoPath..."
        $mounted = Mount-DiskImage -ImagePath $IsoPath -PassThru
        $isoRoot = "$(($mounted | Get-Volume).DriveLetter):\"
        Assert-RhelIso -Root $isoRoot -Iso $IsoPath

        Write-Host "Preparing $target..."
        if ($disk.PartitionStyle -ne 'RAW') {
            Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false
        }
        # MBR so syslinux can make the stick boot on BIOS PCs too. UEFI boots FAT32 on MBR fine.
        Initialize-Disk -Number $DiskNumber -PartitionStyle MBR
        # Windows can only format FAT32 up to 32 GB.
        $partArgs = @{ DiskNumber = $DiskNumber; AssignDriveLetter = $true; MbrType = 'FAT32'; IsActive = $true }
        if ($disk.Size -gt 32GB) { $partArgs.Size = 32GB } else { $partArgs.UseMaximumSize = $true }
        $partition = New-Partition @partArgs
        $volume = Format-Volume -Partition $partition -FileSystem FAT32 -NewFileSystemLabel $Label -Confirm:$false
        $usbRoot = "$($volume.DriveLetter):\"

        Write-Host "Copying files to $usbRoot (this takes a while)..."
        & robocopy.exe $isoRoot $usbRoot /E /R:1 /W:1 /A-:R /NFL /NDL /NJH /NJS /NP | Out-Host
        if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE" }

        $ks = Write-RhelPayload @payloadArgs -Destination $usbRoot
        Write-Host "Wrote $ks, syslinux\syslinux.cfg and patched EFI\BOOT\grub.cfg"

        if ($SyslinuxPath) {
            Write-Host 'Installing syslinux for BIOS boot...'
            & $SyslinuxPath -m -a -d syslinux "$($volume.DriveLetter):" | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "syslinux failed with exit code $LASTEXITCODE" }
            Write-Host "Done. Boot the PC from the USB stick ($usbRoot) in UEFI or BIOS mode."
        }
        else {
            Write-Host "Done. Boot the PC from the USB stick ($usbRoot) in UEFI mode."
            Write-Host 'For BIOS (legacy) boot, run again with -SyslinuxPath pointing to syslinux64.exe.'
        }
    }
    finally {
        if ($mounted) { Dismount-DiskImage -ImagePath $IsoPath | Out-Null }
    }
    return
}

# ---------------------------------------------------------------- Linux USB mode
if (-not $IsLinux) { throw '-Device only works in PowerShell 7 on Linux. Use -DiskNumber on Windows.' }
if ((& id -u) -ne '0') { throw 'Linux USB mode needs root: run it with sudo pwsh.' }
foreach ($tool in 'lsblk', 'wipefs', 'parted', 'mkfs.vfat', 'mount', 'umount', 'udevadm') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "Missing tool '$tool'. On Fedora: sudo dnf install parted dosfstools util-linux. On Ubuntu: sudo apt install parted dosfstools util-linux udev"
    }
}
$syslinux = Get-Command syslinux -ErrorAction SilentlyContinue
$mbrBin = $null
if ($syslinux) {
    $mbrBin = @('/usr/lib/syslinux/mbr/mbr.bin', '/usr/share/syslinux/mbr.bin', '/usr/lib/syslinux/bios/mbr.bin') |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $mbrBin) { Write-Warning 'syslinux is installed but mbr.bin was not found. The stick will only boot in UEFI mode.' }
}
else {
    Write-Warning 'syslinux is not installed, so the stick will only boot in UEFI mode. Install syslinux for BIOS boot.'
}

$info = (& lsblk --json --bytes --output NAME,PATH,TYPE,TRAN,SIZE,MODEL,MOUNTPOINT $Device | Out-String) | ConvertFrom-Json
$dev = @($info.blockdevices)[0]
if ($null -eq $dev -or $dev.type -ne 'disk') { throw "$Device is not a whole disk." }
if ($dev.tran -ne 'usb' -and -not $AllowNonUsbDisk) {
    throw "$Device ($($dev.model)) is on bus '$($dev.tran)', not usb. Use -AllowNonUsbDisk if you are sure."
}
$mountedParts = New-Object System.Collections.Generic.List[string]
$stack = New-Object System.Collections.Generic.Stack[object]
$stack.Push($dev)
while ($stack.Count -gt 0) {
    $node = $stack.Pop()
    if ($node.PSObject.Properties['mountpoint'] -and $node.mountpoint) { $mountedParts.Add("$($node.path) on $($node.mountpoint)") }
    if ($node.PSObject.Properties['children']) { foreach ($child in $node.children) { $stack.Push($child) } }
}
if ($mountedParts.Count -gt 0) {
    throw "$Device is in use ($($mountedParts -join ', ')). Unmount it first."
}

$sizeGb = [math]::Round([double]$dev.size / 1GB, 1)
$target = "$Device '$($dev.model)' ($sizeGb GB)"
if (-not $PSCmdlet.ShouldProcess($target, 'ERASE ALL DATA and write Kickstart installer')) { return }

$work = Join-Path ([System.IO.Path]::GetTempPath()) ("onoffboarder-" + [guid]::NewGuid().ToString('N'))
$isoMount = Join-Path $work 'iso'
$usbMount = Join-Path $work 'usb'
New-Item -ItemType Directory -Path $isoMount, $usbMount -Force | Out-Null
$isoMounted = $false
$usbMounted = $false
function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments)
    & $Exe @Arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$Exe $($Arguments -join ' ') failed with exit code $LASTEXITCODE" }
}
try {
    Write-Host "Mounting $IsoPath..."
    Invoke-Native mount @('-o', 'loop,ro', $IsoPath, $isoMount)
    $isoMounted = $true
    Assert-RhelIso -Root $isoMount -Iso $IsoPath

    Write-Host "Preparing $target..."
    Invoke-Native wipefs @('--all', $Device)
    Invoke-Native parted @('--script', $Device, 'mklabel', 'msdos', 'mkpart', 'primary', 'fat32', '1MiB', '100%', 'set', '1', 'boot', 'on')
    Invoke-Native udevadm @('settle')
    $part = if ($Device -match '\d$') { "${Device}p1" } else { "${Device}1" }
    Invoke-Native mkfs.vfat @('-F', '32', '-n', $Label, $part)
    Invoke-Native mount @($part, $usbMount)
    $usbMounted = $true

    Write-Host "Copying files to $part (this takes a while)..."
    Invoke-Native cp @('-r', '--no-preserve=mode,ownership', "$isoMount/.", $usbMount)

    $ks = Write-RhelPayload @payloadArgs -Destination $usbMount
    Write-Host 'Wrote ks.cfg, syslinux/syslinux.cfg and patched EFI/BOOT/grub.cfg'
    Invoke-Native sync @()
    & umount $usbMount
    $usbMounted = $false

    $bios = $false
    if ($syslinux -and $mbrBin) {
        Write-Host 'Installing syslinux for BIOS boot...'
        Invoke-Native $syslinux.Source @('--install', '--directory', '/syslinux', $part)
        Invoke-Native dd @("if=$mbrBin", "of=$Device", 'bs=440', 'count=1', 'conv=notrunc')
        Invoke-Native sync @()
        $bios = $true
    }
    if ($bios) { Write-Host "Done. Boot the PC from $Device in UEFI or BIOS mode." }
    else { Write-Host "Done. Boot the PC from $Device in UEFI mode." }
}
finally {
    if ($usbMounted) { & umount $usbMount }
    if ($isoMounted) { & umount $isoMount }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
