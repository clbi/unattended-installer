#Requires -Version 5.1
<#
    Pure helpers for building an unattended install USB for the Red Hat family
    (Fedora, RHEL, Rocky Linux, AlmaLinux) with a Kickstart file.
    Nothing in this module touches disks, so it can be tested on any OS.
#>

Set-StrictMode -Version Latest

# The password hash (SHA-512 crypt) is the same format Ubuntu uses.
Import-Module (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'ubuntu') 'OnOffBoarder.Ubuntu.psm1') -Function ConvertTo-Sha512CryptHash

$script:Defaults = @{
    computerName = 'localhost'
    locale       = 'en_US.UTF-8'
    timeZone     = 'Etc/UTC'
    environment  = ''
    repoUrl      = ''
    updates      = @{
        level               = 'all'
        automatic           = $true
        offlinePackagesPath = ''
    }
    keyboard     = @{
        layout  = 'us'
        variant = ''
    }
    account      = @{
        name         = 'localadmin'
        fullName     = ''
        password     = ''
        passwordHash = ''
        passwordFile = ''
    }
    ssh          = @{
        installServer  = $false
        allowPassword  = $false
        authorizedKeys = @()
    }
    disk         = @{
        wipe   = $false
        layout = 'lvm'
    }
    apps         = @()
}

# System account names that exist on a fresh RHEL-family install.
$script:ReservedUserNames = @('root', 'bin', 'daemon', 'adm', 'lp', 'sync', 'shutdown', 'halt', 'mail', 'operator',
    'games', 'ftp', 'nobody', 'dbus', 'systemd-network', 'systemd-resolve', 'systemd-oom', 'tss', 'polkitd',
    'sshd', 'chrony', 'unbound', 'rpc', 'rpcuser')

# Where offline .rpm packages go on the stick.
$script:OfflineRpmFolder = 'onoffboarder/rpms'

# Kernel and initrd every DVD and netinstall ISO of the family has.
$script:KernelPath = '/images/pxeboot/vmlinuz'
$script:InitrdPath = '/images/pxeboot/initrd.img'

function Get-PropertyValue {
    param($Object, [string]$Name, $Default)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [hashtable]) {
        if ($Object.ContainsKey($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function ConvertTo-RhelConfig {
    <#
    .SYNOPSIS
        Merges a parsed RHEL-family config object with defaults and validates it.
        Returns a hashtable. Throws one error listing every problem found.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$InputObject)

    $d = $script:Defaults
    $kbIn = Get-PropertyValue $InputObject 'keyboard' $null
    $accIn = Get-PropertyValue $InputObject 'account' $null
    $sshIn = Get-PropertyValue $InputObject 'ssh' $null
    $diskIn = Get-PropertyValue $InputObject 'disk' $null
    $updIn = Get-PropertyValue $InputObject 'updates' $null
    if ($updIn -is [string]) { $updIn = @{ level = $updIn } }

    $cfg = @{
        computerName = [string](Get-PropertyValue $InputObject 'computerName' $d.computerName)
        locale       = [string](Get-PropertyValue $InputObject 'locale' $d.locale)
        timeZone     = [string](Get-PropertyValue $InputObject 'timeZone' $d.timeZone)
        environment  = [string](Get-PropertyValue $InputObject 'environment' $d.environment)
        repoUrl      = [string](Get-PropertyValue $InputObject 'repoUrl' $d.repoUrl)
        updates      = @{
            level               = [string](Get-PropertyValue $updIn 'level' $d.updates.level)
            automatic           = Get-PropertyValue $updIn 'automatic' $d.updates.automatic
            offlinePackagesPath = [string](Get-PropertyValue $updIn 'offlinePackagesPath' $d.updates.offlinePackagesPath)
        }
        keyboard     = @{
            layout  = [string](Get-PropertyValue $kbIn 'layout' $d.keyboard.layout)
            variant = [string](Get-PropertyValue $kbIn 'variant' $d.keyboard.variant)
        }
        account      = @{
            name         = [string](Get-PropertyValue $accIn 'name' $d.account.name)
            fullName     = [string](Get-PropertyValue $accIn 'fullName' $d.account.fullName)
            password     = [string](Get-PropertyValue $accIn 'password' $d.account.password)
            passwordHash = [string](Get-PropertyValue $accIn 'passwordHash' $d.account.passwordHash)
            passwordFile = [string](Get-PropertyValue $accIn 'passwordFile' $d.account.passwordFile)
        }
        ssh          = @{
            installServer  = Get-PropertyValue $sshIn 'installServer' $d.ssh.installServer
            allowPassword  = Get-PropertyValue $sshIn 'allowPassword' $d.ssh.allowPassword
            authorizedKeys = @()
        }
        disk         = @{
            wipe   = Get-PropertyValue $diskIn 'wipe' $d.disk.wipe
            layout = [string](Get-PropertyValue $diskIn 'layout' $d.disk.layout)
        }
        apps         = @()
    }

    $errors = New-Object System.Collections.Generic.List[string]

    if ($cfg.computerName -notmatch '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$') {
        $errors.Add("computerName '$($cfg.computerName)' must be 1-63 letters, digits or hyphens, not starting or ending with a hyphen.")
    }
    if ($cfg.locale -notmatch '^[a-z]{2,3}(_[A-Z]{2})?(\.[A-Za-z0-9-]+)?(@[a-z]+)?$') {
        $errors.Add("locale '$($cfg.locale)' is not a Linux locale name such as sv_SE.UTF-8.")
    }
    if ($cfg.timeZone -notmatch '^[A-Za-z0-9_+\-]+(/[A-Za-z0-9_+\-]+)*$') {
        $errors.Add("timeZone '$($cfg.timeZone)' must be an IANA time zone such as Europe/Stockholm (not a Windows name).")
    }
    if ($cfg.keyboard.layout -cnotmatch '^[a-z0-9_]+(,[a-z0-9_]+)*$') {
        $errors.Add("keyboard.layout '$($cfg.keyboard.layout)' must be an X keyboard layout such as se or us.")
    }
    if ($cfg.keyboard.variant -cnotmatch '^[a-z0-9_-]*$') {
        $errors.Add("keyboard.variant '$($cfg.keyboard.variant)' must be empty or an X keyboard variant such as nodeadkeys.")
    }
    elseif ($cfg.keyboard.variant -and $cfg.keyboard.layout -match ',') {
        $errors.Add('keyboard.variant only works with a single keyboard.layout.')
    }
    if ($cfg.environment -and $cfg.environment -cnotmatch '^[a-z0-9][a-z0-9-]*$') {
        $errors.Add("environment '$($cfg.environment)' must be empty or an environment id such as server-product-environment.")
    }
    if ($cfg.repoUrl -and $cfg.repoUrl -notmatch '^(https?|ftp|nfs)://[^\s"\\]+$') {
        $errors.Add("repoUrl '$($cfg.repoUrl)' must be empty or an http(s), ftp or nfs URL.")
    }
    if ($cfg.updates.level -notin @('all', 'security', 'none')) {
        $errors.Add("updates.level must be 'all', 'security' or 'none', got '$($cfg.updates.level)'.")
    }

    $name = $cfg.account.name
    if ($name -cnotmatch '^[a-z_][a-z0-9_-]{0,31}$') {
        $errors.Add("account.name '$name' must be 1-32 lowercase letters, digits, '_' or '-', starting with a letter or '_'.")
    }
    elseif ($name -in $script:ReservedUserNames) {
        $errors.Add("account.name '$name' is a system account. Pick another name.")
    }
    if ($cfg.account.fullName -match '[\r\n:"\\]') {
        $errors.Add('account.fullName must be one line without ":", double quotes or backslashes.')
    }
    if ($cfg.account.passwordHash -and $cfg.account.passwordHash -notmatch '^\$(1|5|6|y|2[aby]?)\$[./0-9A-Za-z$=,]+$') {
        $errors.Add('account.passwordHash must be a crypt hash such as the output of "openssl passwd -6", or be empty.')
    }
    $pwSources = @(@('password', 'passwordHash', 'passwordFile') | Where-Object { $cfg.account[$_] })
    if ($pwSources.Count -gt 1) {
        $errors.Add("Set only one of account.password, account.passwordHash and account.passwordFile (found $($pwSources -join ', ')).")
    }

    foreach ($flag in @(
            @{ Name = 'ssh.installServer'; Value = $cfg.ssh.installServer },
            @{ Name = 'ssh.allowPassword'; Value = $cfg.ssh.allowPassword },
            @{ Name = 'disk.wipe'; Value = $cfg.disk.wipe },
            @{ Name = 'updates.automatic'; Value = $cfg.updates.automatic })) {
        if ($flag.Value -isnot [bool]) {
            $errors.Add("$($flag.Name) must be true or false.")
        }
    }

    $keys = New-Object System.Collections.Generic.List[string]
    $i = 0
    foreach ($key in @(Get-PropertyValue $sshIn 'authorizedKeys' @())) {
        if ($null -eq $key) { $i++; continue }
        if ($key -isnot [string] -or $key -notmatch '^(ssh-[a-z0-9]+|ecdsa-sha2-nistp\d+|sk-[a-z0-9@.-]+) [A-Za-z0-9+/=]+( [^\r\n"\\]*)?$') {
            $errors.Add("ssh.authorizedKeys[$i] is not an OpenSSH public key line (ssh-ed25519 AAAA... comment), or its comment has quotes or backslashes.")
        }
        else {
            $keys.Add($key)
        }
        $i++
    }
    $cfg.ssh.authorizedKeys = $keys.ToArray()

    if ($cfg.disk.layout -cnotin @('lvm', 'plain', 'btrfs')) {
        $errors.Add("disk.layout must be 'lvm', 'plain' or 'btrfs', got '$($cfg.disk.layout)'.")
    }

    $apps = New-Object System.Collections.Generic.List[hashtable]
    $i = 0
    foreach ($app in @(Get-PropertyValue $InputObject 'apps' @())) {
        if ($null -eq $app) { $i++; continue }
        if ($app -is [string]) {
            $id = $app; $source = 'dnf'
        }
        else {
            $id = [string](Get-PropertyValue $app 'id' '')
            $source = [string](Get-PropertyValue $app 'source' 'dnf')
        }

        if ($source -eq 'dnf') {
            if ($id -like '@^*') {
                $errors.Add("apps[$i] '$id' is an environment. Put it in ""environment"" without '@^'.")
            }
            elseif ($id -cnotmatch '^@?[A-Za-z0-9][A-Za-z0-9_.+-]*$') {
                $errors.Add("apps[$i] has an invalid package or group name '$id'.")
            }
            else {
                $apps.Add(@{ id = $id; source = 'dnf' })
            }
        }
        elseif ($source -eq 'flatpak') {
            if ($id -cnotmatch '^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+){2,}$') {
                $errors.Add("apps[$i] has an invalid Flatpak app id '$id' (expected something like org.videolan.VLC).")
            }
            else {
                $apps.Add(@{ id = $id; source = 'flatpak' })
            }
        }
        else {
            $errors.Add("apps[$i] source must be 'dnf' or 'flatpak', got '$source'.")
        }
        $i++
    }
    $cfg.apps = $apps.ToArray()

    if ($errors.Count -gt 0) {
        throw ("Invalid OnOffBoarder RHEL config:`n - " + ($errors -join "`n - "))
    }
    return $cfg
}

function Read-RhelConfig {
    <#
    .SYNOPSIS
        Reads a JSON config file and returns a validated hashtable.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Config file not found: $Path"
    }
    # UTF8 explicitly: Windows PowerShell 5.1 would otherwise read it as ANSI.
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    try {
        $obj = $raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Config file $Path is not valid JSON: $($_.Exception.Message)"
    }
    $cfg = ConvertTo-RhelConfig -InputObject $obj

    # A relative passwordFile is relative to the config file.
    if ($cfg.account.passwordFile) {
        $pwFile = $cfg.account.passwordFile
        if (-not [System.IO.Path]::IsPathRooted($pwFile)) {
            $pwFile = Join-Path (Split-Path -Parent (Resolve-Path -LiteralPath $Path).Path) $pwFile
        }
        if (-not (Test-Path -LiteralPath $pwFile -PathType Leaf)) {
            throw "account.passwordFile not found: $pwFile"
        }
        $cfg.account.passwordFile = (Resolve-Path -LiteralPath $pwFile).Path
    }

    # A relative offlinePackagesPath is relative to the config file.
    $pkgPath = $cfg.updates.offlinePackagesPath
    if ($pkgPath) {
        if (-not [System.IO.Path]::IsPathRooted($pkgPath)) {
            $pkgPath = Join-Path (Split-Path -Parent (Resolve-Path -LiteralPath $Path).Path) $pkgPath
        }
        if (-not (Test-Path -LiteralPath $pkgPath -PathType Container)) {
            throw "updates.offlinePackagesPath folder not found: $pkgPath"
        }
        $cfg.updates.offlinePackagesPath = (Resolve-Path -LiteralPath $pkgPath).Path
    }
    return $cfg
}

function Get-OfflineRpmPackages {
    <#
    .SYNOPSIS
        Lists the .rpm files in updates.offlinePackagesPath, in name order.
        Returns nothing when no folder is set.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Config)
    $path = $Config.updates.offlinePackagesPath
    if (-not $path) { return @() }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        throw "updates.offlinePackagesPath folder not found: $path"
    }
    $files = Get-ChildItem -LiteralPath $path -File | Where-Object { $_.Extension -eq '.rpm' } | Sort-Object Name
    return @($files)
}

function Get-KickstartBootArgs {
    <#
    .SYNOPSIS
        The kernel arguments that make Anaconda load its second stage and the
        Kickstart file from the stick, found by its volume label.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Label)
    return "inst.stage2=hd:LABEL=$Label inst.ks=hd:LABEL=${Label}:/ks.cfg"
}

function New-Kickstart {
    <#
    .SYNOPSIS
        Builds ks.cfg content (Anaconda Kickstart) from a validated config hashtable.
    .PARAMETER Label
        Volume label of the stick. %post uses it to find offline .rpm files.
    .PARAMETER Password
        Overrides the config password (for example from a prompt).
    .PARAMETER Salt
        Fixed salt for the password hash. Only for tests; normally random.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [string]$Label = 'ONOFFRHEL',
        [securestring]$Password,
        [string]$Salt
    )

    if ($PSBoundParameters.ContainsKey('Password')) {
        $plain = ([System.Net.NetworkCredential]::new('', $Password)).Password
        if (-not $plain) { throw 'The password must not be empty.' }
        $hash = ConvertTo-Sha512CryptHash -Password $plain -Salt $Salt
    }
    elseif ($Config.account.passwordHash) {
        $hash = $Config.account.passwordHash
    }
    elseif ($Config.account.password) {
        $hash = ConvertTo-Sha512CryptHash -Password $Config.account.password -Salt $Salt
    }
    else {
        throw 'No password: set account.password or account.passwordHash in the config, or pass -Password.'
    }

    $dnfApps = @($Config.apps | Where-Object { $_.source -eq 'dnf' })
    $flatpaks = @($Config.apps | Where-Object { $_.source -eq 'flatpak' })

    $L = New-Object System.Collections.Generic.List[string]
    $L.Add('# Generated by OnOffBoarder. Anaconda Kickstart for Fedora, RHEL, Rocky Linux and AlmaLinux.')
    $L.Add('# The password is a SHA-512 crypt hash. Treat this file as secret anyway.')
    if ($Config.disk.wipe) {
        $L.Add('# disk.wipe is true: this ERASES every disk of the PC except the USB stick, without asking.')
        $L.Add('text')
    }
    else {
        $L.Add('# disk.wipe is false: the installer stops at Installation Destination so you can pick the disk.')
        $L.Add('graphical')
    }
    $L.Add('eula --agreed')
    $L.Add("lang $($Config.locale)")
    $layouts = @($Config.keyboard.layout.Split(','))
    if ($Config.keyboard.variant) { $layouts[0] = "$($layouts[0]) ($($Config.keyboard.variant))" }
    $L.Add('keyboard --xlayouts=' + (($layouts | ForEach-Object { "'$_'" }) -join ','))
    $L.Add("timezone $($Config.timeZone) --utc")
    $L.Add("network --bootproto=dhcp --device=link --activate --hostname=$($Config.computerName)")
    if ($Config.repoUrl) {
        $L.Add("url --url=""$($Config.repoUrl)""")
    }
    $L.Add('rootpw --lock')
    $gecos = $Config.account.fullName
    if (-not $gecos) { $gecos = $Config.account.name }
    $L.Add("user --name=$($Config.account.name) --gecos=""$gecos"" --groups=wheel --iscrypted --password=$hash")
    foreach ($k in $Config.ssh.authorizedKeys) {
        $L.Add("sshkey --username=$($Config.account.name) ""$k""")
    }
    if ($Config.ssh.installServer) {
        $L.Add('firewall --enabled --service=ssh')
        $L.Add('services --enabled=sshd')
    }
    else {
        $L.Add('firewall --enabled')
    }
    $L.Add('firstboot --disable')
    if ($Config.disk.wipe) {
        $L.Add('zerombr')
        $L.Add('clearpart --all --initlabel')
        $L.Add("autopart --type=$($Config.disk.layout)")
    }
    $L.Add('reboot --eject')

    $L.Add('')
    $L.Add('%packages')
    if ($Config.environment) { $L.Add("@^$($Config.environment)") }
    foreach ($app in $dnfApps) { $L.Add($app.id) }
    if ($Config.ssh.installServer) { $L.Add('openssh-server') }
    if ($flatpaks.Count -gt 0) { $L.Add('flatpak') }
    $L.Add('%end')

    $hasRpms = [bool]$Config.updates.offlinePackagesPath
    if ($hasRpms) {
        $usb = '/mnt/onoffboarder-usb'
        $dst = '/mnt/sysimage/var/cache/onoffboarder/rpms'
        $L.Add('')
        $L.Add('# Copy the offline .rpm packages from the stick into the new system.')
        $L.Add('%post --nochroot --log=/mnt/sysimage/root/onoffboarder-copy.log')
        $L.Add("mkdir -p $usb")
        $L.Add("if mount -o ro /dev/disk/by-label/$Label $usb; then")
        $L.Add("  if ls $usb/$($script:OfflineRpmFolder)/*.rpm >/dev/null 2>&1; then")
        $L.Add("    mkdir -p $dst")
        $L.Add("    cp $usb/$($script:OfflineRpmFolder)/*.rpm $dst/")
        $L.Add('  fi')
        $L.Add("  umount $usb")
        $L.Add('fi')
        $L.Add('%end')
    }

    $L.Add('')
    $L.Add('%post --log=/root/onoffboarder-post.log')
    $L.Add('set -x')
    if ($Config.ssh.installServer -and -not $Config.ssh.allowPassword) {
        $L.Add('mkdir -p /etc/ssh/sshd_config.d')
        $L.Add('echo "PasswordAuthentication no" > /etc/ssh/sshd_config.d/50-onoffboarder.conf')
    }
    switch ($Config.updates.level) {
        'all' { $L.Add('dnf -y upgrade --refresh') }
        'security' { $L.Add('dnf -y upgrade --refresh --security') }
    }
    if ($hasRpms) {
        $L.Add('if ls /var/cache/onoffboarder/rpms/*.rpm >/dev/null 2>&1; then')
        $L.Add('  dnf -y install /var/cache/onoffboarder/rpms/*.rpm')
        $L.Add('fi')
        $L.Add('rm -rf /var/cache/onoffboarder')
    }
    if ($Config.updates.automatic -and $Config.updates.level -ne 'none') {
        $type = 'default'
        if ($Config.updates.level -eq 'security') { $type = 'security' }
        $L.Add('# Keep the system up to date: dnf-automatic downloads and applies updates daily.')
        $L.Add('if dnf -y install dnf-automatic; then')
        $L.Add('  if [ -f /etc/dnf/automatic.conf ]; then')
        $L.Add("    sed -i -e 's/^apply_updates *=.*/apply_updates = yes/' -e 's/^upgrade_type *=.*/upgrade_type = $type/' /etc/dnf/automatic.conf")
        $L.Add('  else')
        $L.Add("    printf '[commands]\napply_updates = yes\nupgrade_type = $type\n' > /etc/dnf/automatic.conf")
        $L.Add('  fi')
        $L.Add('  systemctl enable dnf-automatic.timer || systemctl enable dnf5-automatic.timer')
        $L.Add('fi')
    }
    if ($flatpaks.Count -gt 0) {
        $L.Add('flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo')
        foreach ($app in $flatpaks) {
            $L.Add("flatpak install -y --noninteractive flathub $($app.id)")
        }
    }
    $L.Add('%end')

    return ($L -join "`n") + "`n"
}

function Update-RhelGrubConfig {
    <#
    .SYNOPSIS
        Edits a grub.cfg from a RHEL-family ISO (EFI/BOOT/grub.cfg, or
        boot/grub2/grub.cfg) so it boots from the stick into the Kickstart.
    .DESCRIPTION
        - Points "search ... -l" and every hd:LABEL= at the stick's label.
        - Adds inst.ks= to each install entry and drops the media check.
        - Makes the first entry the default and shortens the timeout.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Content,
        [Parameter(Mandatory)][string]$Label,
        [ValidateRange(0, 300)][int]$Timeout = 5
    )

    $text = $Content
    if ($text -notmatch '(?m)^[ \t]*linux(efi)?[ \t]+\S*/images/pxeboot/vmlinuz') {
        throw 'Could not find a "linux /images/pxeboot/vmlinuz" line in grub.cfg. Is this a Fedora/RHEL DVD or netinstall ISO?'
    }

    if ($text -match '(?m)^\s*set\s+timeout=') {
        $text = ([regex]'(?m)^(\s*set\s+timeout=)\S+').Replace($text, "`${1}$Timeout")
    }
    else {
        $text = "set timeout=$Timeout`n" + $text
    }
    if ($text -match '(?m)^\s*set\s+default=') {
        $text = ([regex]'(?m)^(\s*set\s+default=)\S+').Replace($text, '${1}"0"')
    }
    else {
        $text = "set default=`"0`"`n" + $text
    }

    # search --no-floppy --set=root -l 'Rocky-9-5-x86_64-dvd'
    $text = ([regex]"(?m)^([ \t]*search\b[^\r\n]*?(?:-l|--label)[ \t]+)('[^']*'|`"[^`"]*`"|\S+)").Replace($text, "`${1}'$Label'")
    $text = ([regex]'hd:LABEL=[^\s:]+').Replace($text, "hd:LABEL=$Label")

    $ks = "inst.ks=hd:LABEL=${Label}:/ks.cfg"
    $linux = [regex]'(?m)^([ \t]*linux(?:efi)?[ \t]+\S*/images/pxeboot/vmlinuz)([^\r\n]*)'
    $text = $linux.Replace($text, {
            param($m)
            $argsPart = $m.Groups[2].Value
            if ($argsPart -match '(^|\s)inst\.rescue(\s|$)') { return $m.Value }
            $argsPart = ([regex]'[ \t]+rd\.live\.check(?=\s|$)').Replace($argsPart, '')
            if ($argsPart -notmatch '(^|\s)inst\.ks=') {
                if ($argsPart -match '(^|\s)inst\.stage2=\S+') {
                    $argsPart = ([regex]'(inst\.stage2=\S+)').Replace($argsPart, "`${1} $ks", 1)
                }
                else {
                    $argsPart = " inst.stage2=hd:LABEL=$Label $ks" + $argsPart
                }
            }
            return $m.Groups[1].Value + $argsPart
        })
    return $text
}

function New-RhelSyslinuxConfig {
    <#
    .SYNOPSIS
        A small syslinux.cfg for BIOS (legacy) boot from the stick. It needs no
        .c32 menu modules, so any syslinux 6 version can install it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Label,
        [ValidateRange(0, 300)][int]$Timeout = 5
    )
    $bootArgs = Get-KickstartBootArgs -Label $Label
    $lines = @(
        '# Generated by OnOffBoarder. BIOS boot menu: type "rescue" at the boot: prompt for rescue mode.',
        'DEFAULT install',
        'PROMPT 1',
        "TIMEOUT $($Timeout * 10)",
        '',
        'LABEL install',
        "  KERNEL $($script:KernelPath)",
        "  APPEND initrd=$($script:InitrdPath) $bootArgs quiet",
        '',
        'LABEL rescue',
        "  KERNEL $($script:KernelPath)",
        "  APPEND initrd=$($script:InitrdPath) inst.stage2=hd:LABEL=$Label inst.rescue quiet"
    )
    return ($lines -join "`n") + "`n"
}

function Write-Utf8File {
    param([string]$Path, [string]$Content)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    if (Test-Path -LiteralPath $Path) {
        # Files copied from an ISO are often read-only.
        (Get-Item -LiteralPath $Path).IsReadOnly = $false
    }
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function Write-RhelPayload {
    <#
    .SYNOPSIS
        Writes ks.cfg and syslinux/syslinux.cfg to the root of the install
        medium (a USB stick, or a folder for a dry run), patches the ISO's
        grub.cfg files when they are there, and copies offline .rpm files.
    .OUTPUTS
        The path of ks.cfg.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$Destination,
        [string]$Label = 'ONOFFRHEL',
        [securestring]$Password,
        [string]$Salt
    )

    $ksArgs = @{ Config = $Config; Label = $Label }
    if ($PSBoundParameters.ContainsKey('Password')) { $ksArgs.Password = $Password }
    if ($Salt) { $ksArgs.Salt = $Salt }

    $ksPath = Join-Path $Destination 'ks.cfg'
    Write-Utf8File -Path $ksPath -Content (New-Kickstart @ksArgs)
    Write-Utf8File -Path (Join-Path (Join-Path $Destination 'syslinux') 'syslinux.cfg') -Content (New-RhelSyslinuxConfig -Label $Label)

    foreach ($rel in @(@('EFI', 'BOOT', 'grub.cfg'), @('boot', 'grub2', 'grub.cfg'))) {
        $grub = $Destination
        foreach ($part in $rel) { $grub = Join-Path $grub $part }
        if (Test-Path -LiteralPath $grub -PathType Leaf) {
            $content = [System.IO.File]::ReadAllText($grub)
            Write-Utf8File -Path $grub -Content (Update-RhelGrubConfig -Content $content -Label $Label)
        }
    }

    $rpms = @(Get-OfflineRpmPackages -Config $Config)
    if ($rpms.Count -gt 0) {
        $rpmDir = $Destination
        foreach ($part in $script:OfflineRpmFolder.Split('/')) { $rpmDir = Join-Path $rpmDir $part }
        New-Item -ItemType Directory -Path $rpmDir -Force | Out-Null
        foreach ($rpm in $rpms) {
            Copy-Item -LiteralPath $rpm.FullName -Destination (Join-Path $rpmDir $rpm.Name) -Force
        }
    }
    return $ksPath
}

Export-ModuleMember -Function ConvertTo-RhelConfig, Read-RhelConfig, Get-OfflineRpmPackages, Get-KickstartBootArgs,
New-Kickstart, Update-RhelGrubConfig, New-RhelSyslinuxConfig, Write-RhelPayload
