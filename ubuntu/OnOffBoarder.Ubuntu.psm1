#Requires -Version 5.1
<#
    Pure helpers for building an unattended Ubuntu install USB (autoinstall).
    Nothing in this module touches disks, so it can be tested on any OS.
#>

Set-StrictMode -Version Latest

$script:Defaults = @{
    computerName = 'ubuntu'
    locale       = 'en_US.UTF-8'
    timeZone     = 'Etc/UTC'
    source       = ''
    updates      = @{
        level               = 'all'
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

# Alphabet used by crypt(3) for salts and hashes.
$script:CryptAlphabet = './0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'

# Names Ubuntu's installer (Subiquity) refuses for the first user: system users and
# groups, and 'admin', the group Ubuntu uses for sudo. Copied from
# https://github.com/canonical/subiquity/blob/main/reserved-usernames, plus systemd's own users.
$script:ReservedUserNames = @(
    'root', 'daemon', 'bin', 'sys', 'sync', 'games', 'man', 'lp', 'mail', 'news', 'uucp', 'proxy', 'www-data',
    'backup', 'list', 'irc', 'gnats', 'nobody', 'adm', 'tty', 'disk', 'kmem', 'dialout', 'fax', 'voice', 'cdrom',
    'floppy', 'tape', 'sudo', 'audio', 'dip', 'operator', 'src', 'shadow', 'utmp', 'video', 'sasl', 'plugdev',
    'staff', 'users', 'nogroup', 'netplan', 'ftn', 'mysql', 'tac-plus', 'alias', 'qmail', 'qmaild', 'qmails',
    'qmailr', 'qmailq', 'qmaill', 'qmailp', 'asterisk', 'vpopmail', 'vchkpw', 'slurm', 'hacluster', 'haclient',
    'grsec-tpe', 'grsec-sock-all', 'grsec-sock-clt', 'grsec-sock-srv', 'grsec-proc', 'ceph', 'opensrf',
    'libvirt-qemu', 'admin', 'Debian-exim', 'bind', 'crontab', 'cupsys', 'dcc', 'dhcp', 'dictd', 'dnsmasq',
    'dovecot', 'fetchmail', 'firebird', 'ftp', 'fuse', 'gdm', 'haldaemon', 'hplilp', 'identd', 'input', 'jwhois',
    'klog', 'kvm', 'lpadmin', 'maas', 'messagebus', 'mythtv', 'netdev', 'powerdev', 'radvd', 'render', 'saned',
    'sbuild', 'scanner', 'sgx', 'slocate', 'ssh', 'sshd', 'ssl-cert', 'sslwrap', 'statd', 'syslog', 'telnetd',
    'tftpd', 'systemd-network', 'systemd-resolve'
)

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

function ConvertTo-UbuntuConfig {
    <#
    .SYNOPSIS
        Merges a parsed Ubuntu config object with defaults and validates it.
        Returns a hashtable. Throws one error listing every problem found.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$InputObject)

    $d = $script:Defaults
    $kbIn = Get-PropertyValue $InputObject 'keyboard' $null
    $accIn = Get-PropertyValue $InputObject 'account' $null
    $sshIn = Get-PropertyValue $InputObject 'ssh' $null
    $diskIn = Get-PropertyValue $InputObject 'disk' $null

    # "updates" is either the level as a string ("security" / "all"), or an
    # object { "level": ..., "offlinePackagesPath": ... }.
    $updIn = Get-PropertyValue $InputObject 'updates' $null
    if ($updIn -is [string]) { $updIn = @{ level = $updIn } }

    $cfg = @{
        computerName = [string](Get-PropertyValue $InputObject 'computerName' $d.computerName)
        locale       = [string](Get-PropertyValue $InputObject 'locale' $d.locale)
        timeZone     = [string](Get-PropertyValue $InputObject 'timeZone' $d.timeZone)
        source       = [string](Get-PropertyValue $InputObject 'source' $d.source)
        updates      = @{
            level               = [string](Get-PropertyValue $updIn 'level' $d.updates.level)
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

    # Hostname: one DNS label.
    if ($cfg.computerName -notmatch '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$') {
        $errors.Add("computerName '$($cfg.computerName)' must be 1-63 letters, digits or hyphens, not starting or ending with a hyphen.")
    }

    if ($cfg.locale -cnotmatch '^[a-z]{2,3}(_[A-Z]{2})?(\.[A-Za-z0-9-]+)?(@[a-z]+)?$') {
        $errors.Add("locale '$($cfg.locale)' is not a Linux locale name such as sv_SE.UTF-8.")
    }

    if ($cfg.timeZone -notmatch '^[A-Za-z0-9_+\-]+(/[A-Za-z0-9_+\-]+)*$') {
        $errors.Add("timeZone '$($cfg.timeZone)' must be an IANA time zone such as Europe/Stockholm (not a Windows name).")
    }

    if ($cfg.keyboard.layout -cnotmatch '^[a-z0-9_]+(,[a-z0-9_]+)*$') {
        $errors.Add("keyboard.layout '$($cfg.keyboard.layout)' must be an X keyboard layout such as se or us.")
    }
    if ($cfg.keyboard.variant -cnotmatch '^[a-z0-9_,-]*$') {
        $errors.Add("keyboard.variant '$($cfg.keyboard.variant)' must be empty or an X keyboard variant such as nodeadkeys.")
    }

    if ($cfg.source -and $cfg.source -cnotmatch '^[a-z0-9][a-z0-9.-]*$') {
        $errors.Add("source '$($cfg.source)' must be empty or an install source id such as ubuntu-desktop.")
    }

    if ($cfg.updates.level -notin @('security', 'all')) {
        $errors.Add("updates.level must be 'security' or 'all', got '$($cfg.updates.level)'.")
    }

    $name = $cfg.account.name
    if ($name -cnotmatch '^[a-z_][a-z0-9_-]{0,31}$') {
        $errors.Add("account.name '$name' must be 1-32 lowercase letters, digits, '_' or '-', starting with a letter or '_'.")
    }
    elseif ($name -in $script:ReservedUserNames) {
        $errors.Add("account.name '$name' is reserved by Ubuntu. Pick another name.")
    }

    if ($cfg.account.fullName -match '[\r\n:]') {
        $errors.Add('account.fullName must be one line without ":".')
    }

    if ($cfg.account.passwordHash -and $cfg.account.passwordHash -notmatch '^\$(1|5|6|y|2[aby]?)\$\S+$') {
        $errors.Add('account.passwordHash must be a crypt hash such as the output of "openssl passwd -6", or be empty.')
    }
    $pwSources = @(@('password', 'passwordHash', 'passwordFile') | Where-Object { $cfg.account[$_] })
    if ($pwSources.Count -gt 1) {
        $errors.Add("Set only one of account.password, account.passwordHash and account.passwordFile (found $($pwSources -join ', ')).")
    }

    foreach ($flag in @(
            @{ Name = 'ssh.installServer'; Value = $cfg.ssh.installServer },
            @{ Name = 'ssh.allowPassword'; Value = $cfg.ssh.allowPassword },
            @{ Name = 'disk.wipe'; Value = $cfg.disk.wipe })) {
        if ($flag.Value -isnot [bool]) {
            $errors.Add("$($flag.Name) must be true or false.")
        }
    }

    $keys = New-Object System.Collections.Generic.List[string]
    $i = 0
    foreach ($key in @(Get-PropertyValue $sshIn 'authorizedKeys' @())) {
        if ($null -eq $key) { $i++; continue }
        if ($key -isnot [string] -or $key -notmatch '^(ssh-[a-z0-9]+|ecdsa-sha2-nistp\d+|sk-[a-z0-9@.-]+) [A-Za-z0-9+/=]+( [^\r\n]*)?$') {
            $errors.Add("ssh.authorizedKeys[$i] is not an OpenSSH public key line (ssh-ed25519 AAAA... comment).")
        }
        else {
            $keys.Add($key)
        }
        $i++
    }
    $cfg.ssh.authorizedKeys = $keys.ToArray()

    if ($cfg.disk.layout -notin @('lvm', 'direct', 'zfs')) {
        $errors.Add("disk.layout must be 'lvm', 'direct' or 'zfs', got '$($cfg.disk.layout)'.")
    }

    $apps = New-Object System.Collections.Generic.List[hashtable]
    $i = 0
    foreach ($app in @(Get-PropertyValue $InputObject 'apps' @())) {
        if ($null -eq $app) { $i++; continue }
        if ($app -is [string]) {
            $id = $app; $source = 'apt'; $channel = ''; $classic = $false
        }
        else {
            $id = [string](Get-PropertyValue $app 'id' '')
            $source = [string](Get-PropertyValue $app 'source' 'apt')
            $channel = [string](Get-PropertyValue $app 'channel' '')
            $classic = Get-PropertyValue $app 'classic' $false
        }

        if ($source -eq 'apt') {
            if ($id -cnotmatch '^[a-z0-9][a-z0-9+.-]+$') {
                $errors.Add("apps[$i] has an invalid apt package name '$id'.")
            }
            elseif ($channel -or $classic -ne $false) {
                $errors.Add("apps[$i] '$id': channel and classic only apply to snaps.")
            }
            else {
                $apps.Add(@{ id = $id; source = 'apt' })
            }
        }
        elseif ($source -eq 'snap') {
            if ($id -cnotmatch '^[a-z0-9][a-z0-9-]*$') {
                $errors.Add("apps[$i] has an invalid snap name '$id'.")
            }
            elseif ($channel -and $channel -cnotmatch '^[a-z0-9][a-z0-9./-]*$') {
                $errors.Add("apps[$i] '$id' has an invalid channel '$channel'.")
            }
            elseif ($classic -isnot [bool]) {
                $errors.Add("apps[$i] '$id': classic must be true or false.")
            }
            else {
                if (-not $channel) { $channel = 'stable' }
                $apps.Add(@{ id = $id; source = 'snap'; channel = $channel; classic = $classic })
            }
        }
        else {
            $errors.Add("apps[$i] source must be 'apt' or 'snap', got '$source'.")
        }
        $i++
    }
    $cfg.apps = $apps.ToArray()

    if ($errors.Count -gt 0) {
        throw ("Invalid OnOffBoarder Ubuntu config:`n - " + ($errors -join "`n - "))
    }
    return $cfg
}

function Read-UbuntuConfig {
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
    $cfg = ConvertTo-UbuntuConfig -InputObject $obj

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

# Where offline .deb packages go on the stick. The installer sees the stick at /cdrom.
$script:OfflineDebFolder = 'onoffboarder/debs'

function Get-OfflineDebPackages {
    <#
    .SYNOPSIS
        Lists the .deb files in updates.offlinePackagesPath, in name order.
        Returns nothing when no folder is set.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Config)
    $path = $Config.updates.offlinePackagesPath
    if (-not $path) { return @() }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        throw "updates.offlinePackagesPath folder not found: $path"
    }
    $files = Get-ChildItem -LiteralPath $path -File | Where-Object { $_.Extension -eq '.deb' } | Sort-Object Name
    return @($files)
}

function Get-OfflineDebLateCommands {
    <#
    .SYNOPSIS
        late-commands that install the .deb files from the stick into the new
        system. apt resolves their dependencies (from the network if needed).
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    $src = "/cdrom/$($script:OfflineDebFolder)"
    $dst = '/var/cache/onoffboarder/debs'
    return @(
        "if [ -d $src ] && ls $src/*.deb >/dev/null 2>&1; then mkdir -p /target$dst && cp $src/*.deb /target$dst/; fi",
        "if ls /target$dst/*.deb >/dev/null 2>&1; then curtin in-target --target=/target -- sh -c 'DEBIAN_FRONTEND=noninteractive apt-get install -y $dst/*.deb'; fi",
        "rm -rf /target$dst"
    )
}

function ConvertTo-Base64Text {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    return [Convert]::ToBase64String((New-Object System.Text.UTF8Encoding($false)).GetBytes($Text))
}

function Get-ReceiptScriptBase64 {
    # The receipt script with Unix line endings (a Windows checkout may have CRLF), base64 encoded.
    $path = Join-Path (Join-Path $PSScriptRoot 'payload') 'onoffboarder-receipt.sh'
    $text = [System.IO.File]::ReadAllText($path).Replace("`r`n", "`n")
    return (ConvertTo-Base64Text $text)
}

function Format-BuildLine {
    # Same text as Format-OnOffBoarderBuildInfo in common/, kept here so this module stands alone.
    param([Parameter(Mandatory)][System.Collections.IDictionary]$BuildInfo)
    $text = "OnOffBoarder $($BuildInfo['version'])"
    if ($BuildInfo['commit']) { $text += " ($($BuildInfo['commit']))" }
    $text += ", built $($BuildInfo['builtAt'])"
    if ($BuildInfo['config']) { $text += " from $($BuildInfo['config'])" }
    return $text
}

function Get-ReceiptLateCommands {
    <#
    .SYNOPSIS
        late-commands that install the receipt script into the new system,
        write /var/log/onoffboarder/receipt.txt and copy it to the stick.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][hashtable]$Config, [System.Collections.IDictionary]$BuildInfo)
    $bin = '/usr/local/sbin/onoffboarder-receipt'
    $cmds = New-Object System.Collections.Generic.List[string]
    $cmds.Add("mkdir -p /target/usr/local/sbin /target/etc/onoffboarder")
    $cmds.Add("echo $(Get-ReceiptScriptBase64) | base64 -d > /target$bin && chmod 755 /target$bin")
    if ($BuildInfo) {
        $cmds.Add("echo $(ConvertTo-Base64Text ((Format-BuildLine $BuildInfo) + "`n")) | base64 -d > /target/etc/onoffboarder/build.txt")
    }
    # Names are validated (letters, digits, + . -), so they are safe inside double quotes.
    $apt = (@($Config.apps | Where-Object { $_.source -eq 'apt' } | ForEach-Object { $_.id }) -join ' ')
    $snaps = (@($Config.apps | Where-Object { $_.source -eq 'snap' } | ForEach-Object { $_.id }) -join ' ')
    $cmds.Add("curtin in-target --target=/target -- $bin write `"$apt`" `"$snaps`" || true")
    $cmds.Add("sh /target$bin save /target/var/log/onoffboarder/receipt.txt || true")
    return $cmds.ToArray()
}

function Get-ErrorCommands {
    <#
    .SYNOPSIS
        error-commands: when the install fails, save the installer logs to the
        stick's receipts folder so you can read them on another PC.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    return @(
        "echo $(Get-ReceiptScriptBase64) | base64 -d > /tmp/onoffboarder-receipt; tar -czf /tmp/installer-logs.tar.gz -C /var/log installer 2>/dev/null; sh /tmp/onoffboarder-receipt save /tmp/installer-logs.tar.gz || true"
    )
}

function New-CryptSalt {
    <#
    .SYNOPSIS
        Returns a random 16 character salt from the crypt(3) alphabet.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $bytes = New-Object byte[] 16
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    # 256 is a multiple of 64, so modulo keeps the choice uniform.
    return -join ($bytes | ForEach-Object { $script:CryptAlphabet[$_ % 64] })
}

function Add-StreamBytes {
    param([System.IO.MemoryStream]$Stream, [byte[]]$Bytes, [int]$Count = -1)
    if ($Count -lt 0) { $Count = $Bytes.Length }
    if ($Count -gt 0) { $Stream.Write($Bytes, 0, $Count) }
}

function ConvertTo-Sha512CryptHash {
    <#
    .SYNOPSIS
        Hashes a password with SHA-512 crypt ($6$), the format Ubuntu uses in
        /etc/shadow and autoinstall's identity.password.
    .DESCRIPTION
        Implements Ulrich Drepper's SHA-crypt specification with the default
        5000 rounds, so the result matches "openssl passwd -6 -salt <salt>".
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Password,
        [string]$Salt
    )

    if (-not $Salt) { $Salt = New-CryptSalt }
    if ($Salt -notmatch '^[./0-9A-Za-z]+$') { throw 'Salt may only contain ./0-9A-Za-z.' }
    if ($Salt.Length -gt 16) { $Salt = $Salt.Substring(0, 16) }

    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [byte[]]$p = $utf8.GetBytes($Password)
    [byte[]]$s = $utf8.GetBytes($Salt)
    $pl = $p.Length
    $sha = [System.Security.Cryptography.SHA512]::Create()
    try {
        # Digest B = H(P S P)
        $ms = New-Object System.IO.MemoryStream
        Add-StreamBytes $ms $p; Add-StreamBytes $ms $s; Add-StreamBytes $ms $p
        [byte[]]$b = $sha.ComputeHash($ms.ToArray())

        # Digest A = H(P S B... bits)
        $ms = New-Object System.IO.MemoryStream
        Add-StreamBytes $ms $p; Add-StreamBytes $ms $s
        $n = $pl
        while ($n -gt 64) { Add-StreamBytes $ms $b; $n -= 64 }
        Add-StreamBytes $ms $b $n
        $n = $pl
        while ($n -gt 0) {
            if ($n -band 1) { Add-StreamBytes $ms $b } else { Add-StreamBytes $ms $p }
            $n = $n -shr 1
        }
        [byte[]]$a = $sha.ComputeHash($ms.ToArray())

        # P sequence: H(P repeated len(P) times), stretched to len(P) bytes.
        $ms = New-Object System.IO.MemoryStream
        for ($i = 0; $i -lt $pl; $i++) { Add-StreamBytes $ms $p }
        [byte[]]$dp = $sha.ComputeHash($ms.ToArray())
        $pSeq = New-Object byte[] $pl
        for ($i = 0; $i -lt $pl; $i++) { $pSeq[$i] = $dp[$i % 64] }

        # S sequence: H(S repeated 16 + A[0] times), cut to len(S) bytes.
        $ms = New-Object System.IO.MemoryStream
        $times = 16 + [int]$a[0]
        for ($i = 0; $i -lt $times; $i++) { Add-StreamBytes $ms $s }
        [byte[]]$ds = $sha.ComputeHash($ms.ToArray())
        $sSeq = New-Object byte[] $s.Length
        [Array]::Copy($ds, $sSeq, $s.Length)

        [byte[]]$c = $a
        # The hot loop calls .Write directly: PowerShell function calls are slow.
        $pLen = $pSeq.Length; $sLen = $sSeq.Length
        for ($r = 0; $r -lt 5000; $r++) {
            $ms = [System.IO.MemoryStream]::new()
            if ($r -band 1) { $ms.Write($pSeq, 0, $pLen) } else { $ms.Write($c, 0, 64) }
            if ($r % 3) { $ms.Write($sSeq, 0, $sLen) }
            if ($r % 7) { $ms.Write($pSeq, 0, $pLen) }
            if ($r -band 1) { $ms.Write($c, 0, 64) } else { $ms.Write($pSeq, 0, $pLen) }
            $c = $sha.ComputeHash($ms.ToArray())
        }
    }
    finally {
        $sha.Dispose()
    }

    $order = @(0, 21, 42, 22, 43, 1, 44, 2, 23, 3, 24, 45, 25, 46, 4, 47, 5, 26, 6, 27, 48, 28, 49, 7,
        50, 8, 29, 9, 30, 51, 31, 52, 10, 53, 11, 32, 12, 33, 54, 34, 55, 13, 56, 14, 35, 15, 36, 57,
        37, 58, 16, 59, 17, 38, 18, 39, 60, 40, 61, 19, 62, 20, 41)
    $sb = New-Object System.Text.StringBuilder
    for ($g = 0; $g -lt 21; $g++) {
        $w = ([int]$c[$order[3 * $g]] -shl 16) -bor ([int]$c[$order[3 * $g + 1]] -shl 8) -bor [int]$c[$order[3 * $g + 2]]
        for ($k = 0; $k -lt 4; $k++) {
            [void]$sb.Append($script:CryptAlphabet[$w -band 63])
            $w = $w -shr 6
        }
    }
    $w = [int]$c[63]
    for ($k = 0; $k -lt 2; $k++) {
        [void]$sb.Append($script:CryptAlphabet[$w -band 63])
        $w = $w -shr 6
    }
    return '$6$' + $Salt + '$' + $sb.ToString()
}

function Get-SecureStringText {
    param([Parameter(Mandatory)][securestring]$SecureString)
    return ([System.Net.NetworkCredential]::new('', $SecureString)).Password
}

function ConvertTo-YamlString {
    # Single-quoted YAML scalar: only ' needs escaping (as '').
    param([AllowEmptyString()][string]$Value)
    return "'" + $Value.Replace("'", "''") + "'"
}

function ConvertTo-YamlBool {
    param([bool]$Value)
    if ($Value) { return 'true' } else { return 'false' }
}

function New-AutoinstallYaml {
    <#
    .SYNOPSIS
        Builds autoinstall.yaml content (Ubuntu Subiquity autoinstall, version 1)
        from a validated config hashtable.
    .PARAMETER Password
        Overrides the config password (for example from a prompt).
    .PARAMETER Salt
        Fixed salt for the password hash. Only for tests; normally random.
    .PARAMETER BuildInfo
        Build description from Get-OnOffBoarderBuildInfo, shown in a comment
        and in the install receipt.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [securestring]$Password,
        [string]$Salt,
        [System.Collections.IDictionary]$BuildInfo
    )

    $q = { param($v) ConvertTo-YamlString $v }

    if ($PSBoundParameters.ContainsKey('Password')) {
        $plain = Get-SecureStringText $Password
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

    $realName = $Config.account.fullName
    if (-not $realName) { $realName = $Config.account.name }

    $lines = New-Object System.Collections.Generic.List[string]
    $generatedBy = 'OnOffBoarder'
    if ($BuildInfo) { $generatedBy = Format-BuildLine $BuildInfo }
    $lines.Add("# Generated by $generatedBy. Ubuntu autoinstall config (Subiquity, version 1).")
    $lines.Add('# The password is a SHA-512 crypt hash. Treat this file as secret anyway.')
    $lines.Add('version: 1')
    $lines.Add("locale: $(& $q $Config.locale)")
    $lines.Add('keyboard:')
    $lines.Add("  layout: $(& $q $Config.keyboard.layout)")
    $lines.Add("  variant: $(& $q $Config.keyboard.variant)")
    $lines.Add("timezone: $(& $q $Config.timeZone)")
    $lines.Add('identity:')
    $lines.Add("  hostname: $(& $q $Config.computerName)")
    $lines.Add("  username: $(& $q $Config.account.name)")
    $lines.Add("  realname: $(& $q $realName)")
    $lines.Add("  password: $(& $q $hash)")
    $lines.Add('ssh:')
    $lines.Add("  install-server: $(ConvertTo-YamlBool $Config.ssh.installServer)")
    $lines.Add("  allow-pw: $(ConvertTo-YamlBool $Config.ssh.allowPassword)")
    if (@($Config.ssh.authorizedKeys).Count -gt 0) {
        $lines.Add('  authorized-keys:')
        foreach ($k in $Config.ssh.authorizedKeys) { $lines.Add("    - $(& $q $k)") }
    }
    else {
        $lines.Add('  authorized-keys: []')
    }
    $lines.Add('storage:')
    $lines.Add('  layout:')
    $lines.Add("    name: $(& $q $Config.disk.layout)")
    if ($Config.source) {
        $lines.Add('source:')
        $lines.Add("  id: $(& $q $Config.source)")
    }
    $lines.Add("updates: $(& $q $Config.updates.level)")

    $apt = @($Config.apps | Where-Object { $_.source -eq 'apt' })
    $snaps = @($Config.apps | Where-Object { $_.source -eq 'snap' })
    if ($apt.Count -gt 0) {
        $lines.Add('packages:')
        foreach ($app in $apt) { $lines.Add("  - $(& $q $app.id)") }
    }
    if ($snaps.Count -gt 0) {
        $lines.Add('snaps:')
        foreach ($app in $snaps) {
            $lines.Add("  - name: $(& $q $app.id)")
            $lines.Add("    channel: $(& $q $app.channel)")
            $lines.Add("    classic: $(ConvertTo-YamlBool $app.classic)")
        }
    }
    # Offline .debs first, so the receipt lists them as installed.
    $late = New-Object System.Collections.Generic.List[string]
    if ($Config.updates.offlinePackagesPath) {
        foreach ($c in (Get-OfflineDebLateCommands)) { $late.Add($c) }
    }
    $receiptArgs = @{ Config = $Config }
    if ($BuildInfo) { $receiptArgs.BuildInfo = $BuildInfo }
    foreach ($c in (Get-ReceiptLateCommands @receiptArgs)) { $late.Add($c) }
    $lines.Add('late-commands:')
    foreach ($c in $late) { $lines.Add("  - $(& $q $c)") }
    $lines.Add('error-commands:')
    foreach ($c in (Get-ErrorCommands)) { $lines.Add("  - $(& $q $c)") }
    $lines.Add("shutdown: 'reboot'")

    return ($lines -join "`n") + "`n"
}

function Update-UbuntuGrubConfig {
    <#
    .SYNOPSIS
        Edits the ISO's boot/grub/grub.cfg for an unattended start.
    .DESCRIPTION
        Shortens the boot menu timeout. With -Autoinstall, adds the kernel
        argument "autoinstall" to the first menu entry, which makes the
        installer erase the disk without asking "Continue with autoinstall?".
        Without it, the installer still finds autoinstall.yaml on the stick
        but waits for that confirmation.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Content,
        [switch]$Autoinstall,
        [ValidateRange(0, 300)][int]$Timeout = 5
    )

    $text = $Content
    if ($text -match '(?m)^\s*set\s+timeout=\d+') {
        $text = ([regex]'(?m)^(\s*set\s+timeout=)\d+').Replace($text, "`${1}$Timeout", 1)
    }
    else {
        $text = "set timeout=$Timeout`n" + $text
    }

    if ($Autoinstall) {
        $linux = [regex]'(?m)^([ \t]*linux[ \t]+/casper/\S+)([^\r\n]*)'
        $m = $linux.Match($text)
        if (-not $m.Success) {
            throw 'Could not find a "linux /casper/..." line in grub.cfg. Is this an Ubuntu 20.04+ ISO?'
        }
        $argsPart = $m.Groups[2].Value
        if ($argsPart -notmatch '(^|\s)autoinstall(\s|$)') {
            if ($argsPart -match '\s---') {
                $argsPart = ([regex]'\s---').Replace($argsPart, ' autoinstall ---', 1)
            }
            else {
                $argsPart = $argsPart + ' autoinstall'
            }
            $text = $text.Substring(0, $m.Index) + $m.Groups[1].Value + $argsPart + $text.Substring($m.Index + $m.Length)
        }
    }
    return $text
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

function Get-StickInfoJson {
    <# Content of onoffboarder-stick.json at the root of the stick: what it was built with. #>
    [CmdletBinding()]
    param([System.Collections.IDictionary]$BuildInfo)
    $info = [ordered]@{ tool = 'OnOffBoarder' }
    if ($BuildInfo) { foreach ($k in $BuildInfo.Keys) { $info[$k] = $BuildInfo[$k] } }
    $info['receiptsFolder'] = 'receipts'
    return (ConvertTo-Json -InputObject $info)
}

function Write-UbuntuPayload {
    <#
    .SYNOPSIS
        Writes autoinstall.yaml to the root of an Ubuntu install medium (a USB
        stick, or a folder for a dry run), and patches boot/grub/grub.cfg when
        it is there.
    .OUTPUTS
        The path of autoinstall.yaml.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$Destination,
        [securestring]$Password,
        [string]$Salt,
        [System.Collections.IDictionary]$BuildInfo
    )

    $yamlArgs = @{ Config = $Config }
    if ($PSBoundParameters.ContainsKey('Password')) { $yamlArgs.Password = $Password }
    if ($Salt) { $yamlArgs.Salt = $Salt }
    if ($BuildInfo) { $yamlArgs.BuildInfo = $BuildInfo }

    $yamlPath = Join-Path $Destination 'autoinstall.yaml'
    Write-Utf8File -Path $yamlPath -Content (New-AutoinstallYaml @yamlArgs)

    # Marks the stick, so the install can save its receipt (and logs on failure) to it.
    Write-Utf8File -Path (Join-Path $Destination 'onoffboarder-stick.json') -Content (Get-StickInfoJson -BuildInfo $BuildInfo)

    $grub = Join-Path (Join-Path (Join-Path $Destination 'boot') 'grub') 'grub.cfg'
    if (Test-Path -LiteralPath $grub -PathType Leaf) {
        $content = [System.IO.File]::ReadAllText($grub)
        $patched = Update-UbuntuGrubConfig -Content $content -Autoinstall:([bool]$Config.disk.wipe)
        Write-Utf8File -Path $grub -Content $patched
    }

    $debs = @(Get-OfflineDebPackages -Config $Config)
    if ($debs.Count -gt 0) {
        $debDir = $Destination
        foreach ($part in $script:OfflineDebFolder.Split('/')) { $debDir = Join-Path $debDir $part }
        New-Item -ItemType Directory -Path $debDir -Force | Out-Null
        foreach ($deb in $debs) {
            Copy-Item -LiteralPath $deb.FullName -Destination (Join-Path $debDir $deb.Name) -Force
        }
    }

    return $yamlPath
}

Export-ModuleMember -Function ConvertTo-UbuntuConfig, Read-UbuntuConfig, New-CryptSalt, ConvertTo-Sha512CryptHash,
New-AutoinstallYaml, Update-UbuntuGrubConfig, Write-UbuntuPayload, Get-OfflineDebPackages, Get-OfflineDebLateCommands,
Get-ReceiptLateCommands, Get-ErrorCommands, Get-StickInfoJson
