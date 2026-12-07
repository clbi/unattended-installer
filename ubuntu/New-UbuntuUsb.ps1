#Requires -Version 5.1
<#
.SYNOPSIS
    Creates a bootable USB stick that installs Ubuntu unattended (autoinstall),
    together with the apt packages and snaps listed in your config.

.DESCRIPTION
    Four modes:

    Validate mode (-Validate, works anywhere):
        Checks the config against schemas/ubuntu.schema.json (catches typos
        in key names), checks every value, and looks up the apt packages and
        snaps online. Changes nothing. Exit code 0 = ready, 1 = errors.

    USB mode on Windows (-DiskNumber, elevated PowerShell):
    USB mode on Linux   (-Device, pwsh run as root):
        Erases the chosen USB disk, makes one FAT32 partition, copies the
        Ubuntu ISO onto it, writes autoinstall.yaml to the root and shortens
        the boot menu in boot/grub/grub.cfg.

    Folder mode / dry run (-OutputPath, works anywhere):
        Only writes autoinstall.yaml to a folder, so you can inspect it, test
        it in a VM, or copy it onto media made with another tool.

    With disk.wipe false (the default) the installer asks "Continue with
    autoinstall?" before it erases anything. With disk.wipe true the stick
    adds "autoinstall" to the kernel command line and erases the largest
    disk of any PC it boots without asking.

.EXAMPLE
    Get-Disk | Where-Object BusType -eq USB      # find the disk number
    .\New-UbuntuUsb.ps1 -IsoPath D:\ubuntu-24.04.3-desktop-amd64.iso -DiskNumber 2 -ConfigPath ..\config\ubuntu.json

.EXAMPLE
    lsblk -o NAME,TRAN,SIZE,MODEL               # find the device
    sudo pwsh ./ubuntu/New-UbuntuUsb.ps1 -IsoPath ~/ubuntu-24.04.3-live-server-amd64.iso -Device /dev/sdb -ConfigPath ./config/ubuntu.json

.EXAMPLE
    ./ubuntu/New-UbuntuUsb.ps1 -ConfigPath ./config/ubuntu.json -OutputPath ./out

.EXAMPLE
    ./ubuntu/New-UbuntuUsb.ps1 -Validate -ConfigPath ./config/ubuntu.json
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

    # Only check the config (schema, values, apt packages and snaps), then stop.
    [Parameter(Mandatory, ParameterSetName = 'Validate')]
    [switch]$Validate,

    # With -Validate: do not look up packages and snaps online.
    [Parameter(ParameterSetName = 'Validate')]
    [switch]$SkipOnlineChecks,

    [string]$ConfigPath = (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'config') 'ubuntu.json'),

    # Password for the local account. If omitted and the config has none, you are prompted.
    [securestring]$Password,

    [ValidatePattern('^[A-Z0-9_]{1,11}$')]
    [string]$Label = 'ONOFFUBU',

    # Allow a disk that does not report a USB bus (some USB SSDs report SCSI/NVMe).
    [Parameter(ParameterSetName = 'Usb')]
    [Parameter(ParameterSetName = 'LinuxUsb')]
    [switch]$AllowNonUsbDisk
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'OnOffBoarder.Ubuntu.psm1') -Force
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
        $schema = Read-JsonFile -Path (Get-OnOffBoarderSchemaPath -Os ubuntu)
        $schemaErrors = @(Test-OnOffBoarderSchema -InputObject $raw -Schema $schema)
        foreach ($e in $schemaErrors) { $errors.Add($e) }
        if ($schemaErrors.Count -eq 0) { $info.Add('matches schemas/ubuntu.schema.json') }

        $config = $null
        try { $config = Read-UbuntuConfig -Path $ConfigPath }
        catch {
            foreach ($line in ($_.Exception.Message -split "`n")) {
                $line = $line.Trim().TrimStart('-').Trim()
                if ($line -and $line -notlike 'Invalid OnOffBoarder Ubuntu config*' -and -not $errors.Contains($line)) { $errors.Add($line) }
            }
        }
        if ($config) {
            $info.Add("$(@($config.apps).Count) app(s), updates during install: $($config.updates.level)")
            if ($config.account.password) {
                $warnings.Add('account.password is in plain text in the config. Use account.passwordHash (tools/New-PasswordHash.ps1), account.passwordFile, or type it when you build.')
            }
            if ($config.account.passwordFile) {
                try { $null = Read-PasswordFile -Path $config.account.passwordFile; $info.Add('account.passwordFile can be decrypted') }
                catch { $errors.Add($_.Exception.Message) }
            }
            if ($config.disk.wipe) {
                $warnings.Add('disk.wipe is true: the stick erases the largest disk of every PC it boots, without asking. Label it.')
            }
            if ($config.ssh.allowPassword) {
                $warnings.Add('ssh.allowPassword is true: anyone who can reach the PC can try to guess the password over SSH.')
            }
            if ($config.updates.offlinePackagesPath -and @(Get-OfflineDebPackages -Config $config).Count -eq 0) {
                $warnings.Add("updates.offlinePackagesPath has no .deb files: $($config.updates.offlinePackagesPath)")
            }
            if ($SkipOnlineChecks) {
                $info.Add('packages and snaps not checked online (-SkipOnlineChecks)')
            }
            else {
                foreach ($app in $config.apps) {
                    if ($app.source -eq 'snap') { $result = Test-SnapName -Name $app.id; $what = 'snap' }
                    else { $result = Test-AptPackageName -Name $app.id; $what = 'apt package' }
                    switch ($result) {
                        'found' { $info.Add("$what $($app.id) exists") }
                        'not-found' { $errors.Add("apps: $what '$($app.id)' was not found in Ubuntu's archive or the Snap Store. Check the name with: $(if ($what -eq 'snap') { 'snap find' } else { 'apt search' }) $($app.id)") }
                        default { $warnings.Add("apps: could not check $what '$($app.id)' online.") }
                    }
                }
            }
        }
    }
    exit (Write-ValidationReport -ConfigPath $ConfigPath -Errors $errors.ToArray() -Warnings $warnings.ToArray() -Info $info.ToArray())
}

$config = Read-UbuntuConfig -Path $ConfigPath
$buildInfo = Get-OnOffBoarderBuildInfo -Os ubuntu -ConfigPath $ConfigPath
Write-Host (Format-OnOffBoarderBuildInfo $buildInfo)
Write-Host "Config: $ConfigPath ($(@($config.apps).Count) apps)"
Write-Host "Updates during install: $($config.updates.level)"
$debs = @(Get-OfflineDebPackages -Config $config)
if ($debs.Count -gt 0) {
    Write-Host "Offline .deb packages: $($debs.Count) from $($config.updates.offlinePackagesPath)"
}
elseif ($config.updates.offlinePackagesPath) {
    Write-Warning "updates.offlinePackagesPath has no .deb files: $($config.updates.offlinePackagesPath)"
}
if ($config.disk.wipe) {
    Write-Warning 'disk.wipe is true: the USB will ERASE the largest disk of every PC it boots, without asking.'
}
if ($config.account.password) {
    Write-Warning 'account.password is in plain text in the config file. Use account.passwordHash (tools/New-PasswordHash.ps1) or type it when you build.'
}

# Password: -Password, then account.passwordFile, then the config's hash or password, then a prompt.
$payloadArgs = @{ Config = $config; BuildInfo = $buildInfo }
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
    $yaml = Write-UbuntuPayload @payloadArgs -Destination $OutputPath
    Write-Host "Wrote $yaml and onoffboarder-stick.json"
    Write-Host 'Copy both to the root of an Ubuntu USB stick (next to the casper folder).'
    if ($debs.Count -gt 0) {
        Write-Host 'Copy the onoffboarder folder (offline .deb packages) to the root of the stick too.'
    }
    if ($config.disk.wipe) {
        Write-Host 'Add "autoinstall" before "---" on the linux line in boot/grub/grub.cfg to skip the confirmation.'
    }
    return
}

function Assert-IsoFitsFat32 {
    param([string]$Root)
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

    $disk = Get-Disk -Number $DiskNumber
    if ($disk.IsBoot -or $disk.IsSystem) {
        throw "Disk $DiskNumber is a system or boot disk. Refusing to touch it."
    }
    if ($disk.BusType -ne 'USB' -and -not $AllowNonUsbDisk) {
        throw "Disk $DiskNumber ($($disk.FriendlyName)) has BusType '$($disk.BusType)', not USB. Use -AllowNonUsbDisk if you are sure."
    }

    $sizeGb = [math]::Round($disk.Size / 1GB, 1)
    $target = "disk $DiskNumber '$($disk.FriendlyName)' ($sizeGb GB)"
    if (-not $PSCmdlet.ShouldProcess($target, 'ERASE ALL DATA and write Ubuntu installer')) { return }

    $mounted = $null
    try {
        Write-Host "Mounting $IsoPath..."
        $mounted = Mount-DiskImage -ImagePath $IsoPath -PassThru
        $isoRoot = "$(($mounted | Get-Volume).DriveLetter):\"
        if (-not (Test-Path -LiteralPath (Join-Path $isoRoot 'casper'))) {
            throw "$IsoPath does not look like an Ubuntu ISO (no casper folder)."
        }
        Assert-IsoFitsFat32 -Root $isoRoot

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

        Write-Host "Copying files to $usbRoot (this takes a while)..."
        & robocopy.exe $isoRoot $usbRoot /E /R:1 /W:1 /A-:R /NFL /NDL /NJH /NJS /NP | Out-Host
        if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE" }

        $yaml = Write-UbuntuPayload @payloadArgs -Destination $usbRoot
        Write-Host "Wrote $yaml and patched boot\grub\grub.cfg"
        Write-Host "Done. Boot the PC from the USB stick ($usbRoot) in UEFI mode."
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
        throw "Missing tool '$tool'. On Ubuntu: sudo apt install parted dosfstools util-linux udev"
    }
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
if (-not $PSCmdlet.ShouldProcess($target, 'ERASE ALL DATA and write Ubuntu installer')) { return }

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
    if (-not (Test-Path -LiteralPath (Join-Path $isoMount 'casper'))) {
        throw "$IsoPath does not look like an Ubuntu ISO (no casper folder)."
    }
    Assert-IsoFitsFat32 -Root $isoMount

    Write-Host "Preparing $target..."
    Invoke-Native wipefs @('--all', $Device)
    Invoke-Native parted @('--script', $Device, 'mklabel', 'gpt', 'mkpart', $Label, 'fat32', '1MiB', '100%', 'set', '1', 'esp', 'on')
    Invoke-Native udevadm @('settle')
    $part = if ($Device -match '\d$') { "${Device}p1" } else { "${Device}1" }
    Invoke-Native mkfs.vfat @('-F', '32', '-n', $Label, $part)
    Invoke-Native mount @($part, $usbMount)
    $usbMounted = $true

    Write-Host "Copying files to $part (this takes a while)..."
    Invoke-Native cp @('-r', '--no-preserve=mode,ownership', "$isoMount/.", $usbMount)

    $yaml = Write-UbuntuPayload @payloadArgs -Destination $usbMount
    Write-Host "Wrote autoinstall.yaml and patched boot/grub/grub.cfg"
    Invoke-Native sync @()
    Write-Host "Done. Boot the PC from $Device in UEFI mode."
}
finally {
    if ($usbMounted) { & umount $usbMount }
    if ($isoMounted) { & umount $isoMount }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
