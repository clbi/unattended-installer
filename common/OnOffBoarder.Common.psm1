#Requires -Version 5.1
<#
    Helpers shared by the Windows and Ubuntu USB creators: version and build
    info, config validation against a JSON schema, online checks of app ids,
    and reading an encrypted password file.
    Nothing in this module touches disks.
#>

Set-StrictMode -Version Latest

$script:RepoRoot = Split-Path -Parent $PSScriptRoot

function Get-OnOffBoarderVersion {
    <#
    .SYNOPSIS
        Returns the version in the VERSION file at the repository root.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Path = (Join-Path $script:RepoRoot 'VERSION'))
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '0.0.0-unknown' }
    return (Get-Content -LiteralPath $Path -Raw).Trim()
}

function Get-OnOffBoarderCommit {
    <#
    .SYNOPSIS
        Returns the short git commit of the repository, with "-dirty" when there
        are local changes. Empty when git or the .git folder is missing (for
        example a release zip).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Path = $script:RepoRoot)
    if (-not (Test-Path -LiteralPath (Join-Path $Path '.git'))) { return '' }
    $git = Get-Command git -ErrorAction SilentlyContinue
    if (-not $git) { return '' }
    try {
        $commit = (& $git.Source -C $Path rev-parse --short HEAD 2>$null | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or -not $commit) { return '' }
        $changes = (& $git.Source -C $Path status --porcelain --untracked-files=no 2>$null | Out-String).Trim()
        if ($changes) { $commit += '-dirty' }
        return $commit
    }
    catch { return '' }
}

function Get-OnOffBoarderBuildInfo {
    <#
    .SYNOPSIS
        Describes this build of a stick: tool version, git commit, time, config
        file and OS. Written to the stick and into the install receipt so you can
        always tell what a stick was built with.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('windows', 'ubuntu', 'rhel')][string]$Os,
        [string]$ConfigPath = '',
        [string]$Version = (Get-OnOffBoarderVersion),
        [string]$Commit = (Get-OnOffBoarderCommit),
        [datetime]$Time = (Get-Date)
    )
    $configName = ''
    if ($ConfigPath) { $configName = Split-Path -Leaf $ConfigPath }
    return [ordered]@{
        tool     = 'OnOffBoarder'
        version  = $Version
        commit   = $Commit
        os       = $Os
        config   = $configName
        builtAt  = $Time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        builtOn  = [System.Environment]::MachineName
    }
}

function Format-OnOffBoarderBuildInfo {
    <#
    .SYNOPSIS
        One line such as "OnOffBoarder 1.0.0 (abc1234), built 2026-12-07T19:00:00Z from windows.json".
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$BuildInfo)
    $text = "OnOffBoarder $($BuildInfo.version)"
    if ($BuildInfo.commit) { $text += " ($($BuildInfo.commit))" }
    $text += ", built $($BuildInfo.builtAt)"
    if ($BuildInfo.config) { $text += " from $($BuildInfo.config)" }
    return $text
}

# ------------------------------------------------------------------ JSON schema

function Get-JsonTypeName {
    param($Value)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [string]) { return 'string' }
    if ($Value -is [bool]) { return 'boolean' }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte]) { return 'integer' }
    if ($Value -is [double] -or $Value -is [decimal] -or $Value -is [single]) {
        if ([math]::Floor([double]$Value) -eq [double]$Value) { return 'integer' }
        return 'number'
    }
    if ($Value -is [System.Collections.IDictionary] -or $Value -is [System.Management.Automation.PSCustomObject]) { return 'object' }
    if ($Value -is [System.Collections.IList]) { return 'array' }
    return 'unknown'
}

function Get-ObjectProperties {
    # Name/value pairs of a parsed JSON object or a hashtable, in order.
    param($Object)
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($k in $Object.Keys) { [pscustomobject]@{ Name = [string]$k; Value = $Object[$k] } }
    }
    else {
        foreach ($p in $Object.PSObject.Properties) { [pscustomobject]@{ Name = $p.Name; Value = $p.Value } }
    }
}

function Get-SchemaKeyword {
    param($Schema, [string]$Name)
    if ($null -eq $Schema) { return $null }
    if ($Schema -is [System.Collections.IDictionary]) {
        if ($Schema.Contains($Name)) { return $Schema[$Name] }
        return $null
    }
    $p = $Schema.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

function Test-HasSchemaKeyword {
    param($Schema, [string]$Name)
    if ($Schema -is [System.Collections.IDictionary]) { return $Schema.Contains($Name) }
    return [bool]$Schema.PSObject.Properties[$Name]
}

function Get-EditDistance {
    # Levenshtein distance, used to suggest the key you probably meant.
    param([string]$A, [string]$B)
    $a1 = $A.ToLowerInvariant(); $b1 = $B.ToLowerInvariant()
    if ($a1.Length -eq 0) { return $b1.Length }
    if ($b1.Length -eq 0) { return $a1.Length }
    $prev = 0..$b1.Length
    for ($i = 1; $i -le $a1.Length; $i++) {
        $cur = @($i) + (1..$b1.Length | ForEach-Object { 0 })
        for ($j = 1; $j -le $b1.Length; $j++) {
            $cost = [int]($a1[$i - 1] -ne $b1[$j - 1])
            $cur[$j] = [math]::Min([math]::Min($cur[$j - 1] + 1, $prev[$j] + 1), $prev[$j - 1] + $cost)
        }
        $prev = $cur
    }
    return $prev[$b1.Length]
}

function Join-JsonPath {
    param([string]$Parent, [string]$Name)
    if (-not $Parent) { return $Name }
    return "$Parent.$Name"
}

function Test-SchemaNode {
    param($Value, $Schema, [string]$Path, [System.Collections.Generic.List[string]]$Errors)

    $where = $Path
    if (-not $where) { $where = '(config)' }

    $anyOf = Get-SchemaKeyword $Schema 'anyOf'
    if ($null -ne $anyOf) {
        $branches = @($anyOf)
        $actual = Get-JsonTypeName $Value
        $matching = $null
        foreach ($branch in $branches) {
            $tmp = New-Object System.Collections.Generic.List[string]
            Test-SchemaNode -Value $Value -Schema $branch -Path $Path -Errors $tmp
            if ($tmp.Count -eq 0) { return }
            $t = Get-SchemaKeyword $branch 'type'
            if ($null -eq $matching -and $null -ne $t -and (@($t) -contains $actual -or ($actual -eq 'integer' -and @($t) -contains 'number'))) {
                $matching = $tmp
            }
        }
        if ($null -ne $matching) { foreach ($e in $matching) { $Errors.Add($e) } }
        else {
            $types = @($branches | ForEach-Object { Get-SchemaKeyword $_ 'type' } | Where-Object { $_ }) -join ' or '
            $Errors.Add("${where}: must be $types, not $actual.")
        }
        return
    }

    $type = Get-SchemaKeyword $Schema 'type'
    $actualType = Get-JsonTypeName $Value
    if ($null -ne $type) {
        $allowed = @($type)
        $ok = ($allowed -contains $actualType) -or ($actualType -eq 'integer' -and $allowed -contains 'number')
        if (-not $ok) {
            $shown = $actualType
            if ($actualType -eq 'string') { $shown = "string '$Value'" }
            $Errors.Add("${where}: must be $($allowed -join ' or '), not $shown.")
            return
        }
    }

    $enum = Get-SchemaKeyword $Schema 'enum'
    if ($null -ne $enum -and @($enum) -notcontains $Value) {
        $Errors.Add("${where}: '$Value' is not allowed. Use one of: $((@($enum) | ForEach-Object { "'$_'" }) -join ', ').")
    }

    switch ($actualType) {
        'string' {
            $pattern = Get-SchemaKeyword $Schema 'pattern'
            if ($pattern -and $Value -cnotmatch $pattern) {
                $hint = Get-SchemaKeyword $Schema 'description'
                $msg = "${where}: '$Value' has the wrong format."
                if ($hint) { $msg += " $hint" }
                $Errors.Add($msg)
            }
            $minLength = Get-SchemaKeyword $Schema 'minLength'
            if ($null -ne $minLength -and $Value.Length -lt $minLength) { $Errors.Add("${where}: must be at least $minLength characters.") }
            $maxLength = Get-SchemaKeyword $Schema 'maxLength'
            if ($null -ne $maxLength -and $Value.Length -gt $maxLength) { $Errors.Add("${where}: must be at most $maxLength characters.") }
        }
        { $_ -in 'integer', 'number' } {
            $min = Get-SchemaKeyword $Schema 'minimum'
            if ($null -ne $min -and $Value -lt $min) { $Errors.Add("${where}: must be $min or more, not $Value.") }
            $max = Get-SchemaKeyword $Schema 'maximum'
            if ($null -ne $max -and $Value -gt $max) { $Errors.Add("${where}: must be $max or less, not $Value.") }
        }
        'array' {
            $items = Get-SchemaKeyword $Schema 'items'
            if ($null -ne $items) {
                $i = 0
                foreach ($item in $Value) {
                    Test-SchemaNode -Value $item -Schema $items -Path "$Path[$i]" -Errors $Errors
                    $i++
                }
            }
        }
        'object' {
            $props = Get-SchemaKeyword $Schema 'properties'
            $known = @()
            if ($null -ne $props) { $known = @(Get-ObjectProperties $props | ForEach-Object { $_.Name }) }
            $present = @(Get-ObjectProperties $Value)
            $presentNames = @($present | ForEach-Object { $_.Name })
            foreach ($req in @(Get-SchemaKeyword $Schema 'required')) {
                if ($req -and $presentNames -notcontains $req) {
                    $Errors.Add("$(Join-JsonPath $Path $req): is required.")
                }
            }
            $additional = Get-SchemaKeyword $Schema 'additionalProperties'
            foreach ($p in $present) {
                $childPath = Join-JsonPath $Path $p.Name
                if ($known -ccontains $p.Name) {
                    Test-SchemaNode -Value $p.Value -Schema (Get-SchemaKeyword $props $p.Name) -Path $childPath -Errors $Errors
                }
                elseif ($additional -is [bool] -and -not $additional) {
                    $msg = "${childPath}: unknown key, it would be ignored."
                    $best = $known | Sort-Object { Get-EditDistance $p.Name $_ } | Select-Object -First 1
                    if ($best -and (Get-EditDistance $p.Name $best) -le 3) { $msg += " Did you mean '$best'?" }
                    elseif ($known.Count -gt 0) { $msg += " Known keys: $($known -join ', ')." }
                    $Errors.Add($msg)
                }
            }
        }
    }
}

function Test-OnOffBoarderSchema {
    <#
    .SYNOPSIS
        Checks a parsed JSON config against a JSON schema and returns a list of
        readable problems (empty when it is valid).
    .DESCRIPTION
        Supports the parts of JSON Schema the OnOffBoarder schemas use: type,
        properties, required, additionalProperties: false, items, enum, pattern,
        minimum, maximum, minLength, maxLength and anyOf. It works the same in
        Windows PowerShell 5.1 and PowerShell 7, which Test-Json does not.
        Unknown keys (usually typos) are reported with a suggestion.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][AllowNull()]$InputObject,
        [Parameter(Mandatory)]$Schema
    )
    $errors = New-Object System.Collections.Generic.List[string]
    Test-SchemaNode -Value $InputObject -Schema $Schema -Path '' -Errors $errors
    # Unrolled: callers wrap the result in @() to get an array, empty when valid.
    return $errors.ToArray()
}

function Read-JsonFile {
    param([Parameter(Mandatory)][string]$Path)
    # UTF8 explicitly: Windows PowerShell 5.1 would otherwise read it as ANSI.
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    return ($raw | ConvertFrom-Json -ErrorAction Stop)
}

function Get-OnOffBoarderSchemaPath {
    param([Parameter(Mandatory)][ValidateSet('windows', 'ubuntu', 'rhel')][string]$Os)
    return (Join-Path (Join-Path $script:RepoRoot 'schemas') "$Os.schema.json")
}

# ------------------------------------------------------------------ online checks

function Invoke-HttpStatus {
    <# Returns the HTTP status code for a GET/HEAD request, or 0 when there was no answer. #>
    param([Parameter(Mandatory)][string]$Uri, [string]$Method = 'Head', [hashtable]$Headers = @{})
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    }
    catch { Write-Verbose 'Could not enable TLS 1.2.' }
    try {
        $r = Invoke-WebRequest -Uri $Uri -Method $Method -Headers $Headers -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop
        return [int]$r.StatusCode
    }
    catch {
        $resp = $null
        if ($_.Exception.PSObject.Properties['Response']) { $resp = $_.Exception.Response }
        if ($resp) { return [int]$resp.StatusCode }
        return 0
    }
}

function Test-WingetPackageId {
    <#
    .SYNOPSIS
        Checks that a winget package id exists. Returns 'found', 'not-found' or
        'unknown' (could not check).
    .DESCRIPTION
        Uses winget itself when it is installed (this also checks msstore ids).
        Otherwise looks the id up in the public winget-pkgs repository on
        GitHub, which only covers the winget source and is case sensitive.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Id,
        [ValidateSet('winget', 'msstore')][string]$Source = 'winget'
    )
    if ($Id -notmatch '^[A-Za-z0-9][A-Za-z0-9._+\-]*$') { return 'not-found' }

    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if ($winget) {
        & $winget.Source show --id $Id --exact --source $Source --accept-source-agreements --disable-interactivity *> $null
        if ($LASTEXITCODE -eq 0) { return 'found' }
        # 0x8A150014 (-1978335212): no package found matching the criteria.
        if ($LASTEXITCODE -eq -1978335212) { return 'not-found' }
        return 'unknown'
    }

    if ($Source -ne 'winget') { return 'unknown' }
    $segments = @($Id.Split('.') | ForEach-Object { [uri]::EscapeDataString($_) })
    $uri = 'https://github.com/microsoft/winget-pkgs/tree/master/manifests/{0}/{1}' -f $Id.Substring(0, 1).ToLowerInvariant(), ($segments -join '/')
    switch (Invoke-HttpStatus -Uri $uri) {
        200 { return 'found' }
        404 { return 'not-found' }
        default { return 'unknown' }
    }
}

function Test-SnapName {
    <# Checks a snap name in the Snap Store. Returns 'found', 'not-found' or 'unknown'. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)
    $code = Invoke-HttpStatus -Uri "https://api.snapcraft.io/v2/snaps/info/$([uri]::EscapeDataString($Name))" -Method Get -Headers @{ 'Snap-Device-Series' = '16' }
    switch ($code) {
        200 { return 'found' }
        404 { return 'not-found' }
        default { return 'unknown' }
    }
}

function Test-FlatpakAppId {
    <# Checks a Flatpak app id on Flathub. Returns 'found', 'not-found' or 'unknown'. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Id)
    $code = Invoke-HttpStatus -Uri "https://flathub.org/api/v2/appstream/$([uri]::EscapeDataString($Id))" -Method Get
    switch ($code) {
        200 { return 'found' }
        404 { return 'not-found' }
        default { return 'unknown' }
    }
}

function Test-AptPackageName {
    <#
    Checks that an apt package name is published in Ubuntu's primary archive
    (any release) through the Launchpad API. Returns 'found', 'not-found' or
    'unknown'. Packages from PPAs or other repositories show as not found.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)
    $uri = 'https://api.launchpad.net/1.0/ubuntu/+archive/primary?ws.op=getPublishedBinaries&exact_match=true&ws.size=1&binary_name=' + [uri]::EscapeDataString($Name)
    try {
        $r = Invoke-RestMethod -Uri $uri -TimeoutSec 20 -ErrorAction Stop
        if ($r.PSObject.Properties['entries']) {
            if (@($r.entries).Count -gt 0) { return 'found' }
            return 'not-found'
        }
        return 'unknown'
    }
    catch { return 'unknown' }
}

# ------------------------------------------------------------------ passwords

function Test-IsWindowsHost {
    return ([System.Environment]::OSVersion.Platform -eq 'Win32NT')
}

function Read-PasswordFile {
    <#
    .SYNOPSIS
        Reads a password file made with
            Read-Host -AsSecureString | ConvertFrom-SecureString | Set-Content <file>
        The file is encrypted with Windows DPAPI: only the same Windows user on
        the same PC can read it.
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-IsWindowsHost)) {
        throw "account.passwordFile needs Windows (it is encrypted with DPAPI). On Linux use -Password, the prompt, or account.passwordHash (Ubuntu)."
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Password file not found: $Path"
    }
    $text = (Get-Content -LiteralPath $Path -Raw).Trim()
    try {
        return (ConvertTo-SecureString -String $text -ErrorAction Stop)
    }
    catch {
        throw "Could not decrypt the password file $Path. It only works for the Windows user and PC that created it. Make a new one: Read-Host -AsSecureString | ConvertFrom-SecureString | Set-Content '$Path'"
    }
}

function Resolve-ConfigRelativePath {
    <# Resolves a path from a config file relative to the config file's folder. #>
    param([Parameter(Mandatory)][string]$ConfigPath, [Parameter(Mandatory)][string]$Path)
    if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
    return (Join-Path (Split-Path -Parent (Resolve-Path -LiteralPath $ConfigPath).Path) $Path)
}

# ------------------------------------------------------------------ validation report

function Write-ValidationReport {
    <#
    .SYNOPSIS
        Prints the result of -Validate and returns the exit code (0 = no errors).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [AllowEmptyCollection()][string[]]$Errors = @(),
        [AllowEmptyCollection()][string[]]$Warnings = @(),
        [AllowEmptyCollection()][string[]]$Info = @()
    )
    Write-Host "Validating $ConfigPath"
    foreach ($line in $Info) { Write-Host "  ok       $line" }
    foreach ($line in $Warnings) { Write-Host "  WARNING  $line" -ForegroundColor Yellow }
    foreach ($line in $Errors) { Write-Host "  ERROR    $line" -ForegroundColor Red }
    if (@($Errors).Count -gt 0) {
        Write-Host "$(@($Errors).Count) error(s), $(@($Warnings).Count) warning(s). Fix the errors before you build a stick." -ForegroundColor Red
        return 1
    }
    Write-Host "No errors, $(@($Warnings).Count) warning(s). The config is ready." -ForegroundColor Green
    return 0
}

# ------------------------------------------------------------------ USB disk

function Initialize-UsbDisk {
    <#
    .SYNOPSIS
        Erases a disk and leaves it empty with the given partition style.
    .DESCRIPTION
        Clear-Disk does not always leave a disk RAW: a stick that had a
        partition table usually stays MBR or GPT, only without partitions.
        Initialize-Disk then fails ("The disk has already been initialized"),
        so this checks the style after clearing and initializes a RAW disk,
        converts an empty disk of the other style with Set-Disk, and leaves a
        disk that already has the right style as it is.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$DiskNumber,
        [Parameter(Mandatory)][ValidateSet('GPT', 'MBR')][string]$PartitionStyle
    )
    $disk = Get-Disk -Number $DiskNumber
    if ([string]$disk.PartitionStyle -ne 'RAW') {
        Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false
        $disk = Get-Disk -Number $DiskNumber
    }
    $style = [string]$disk.PartitionStyle
    if ($style -eq 'RAW') {
        Initialize-Disk -Number $DiskNumber -PartitionStyle $PartitionStyle
    }
    elseif ($style -ne $PartitionStyle) {
        Set-Disk -Number $DiskNumber -PartitionStyle $PartitionStyle
    }
    $final = [string](Get-Disk -Number $DiskNumber).PartitionStyle
    if ($final -ne $PartitionStyle) {
        throw "Disk $DiskNumber is $final after preparing it, expected $PartitionStyle."
    }
}

Export-ModuleMember -Function Get-OnOffBoarderVersion, Get-OnOffBoarderCommit, Get-OnOffBoarderBuildInfo,
Format-OnOffBoarderBuildInfo, Test-OnOffBoarderSchema, Read-JsonFile, Get-OnOffBoarderSchemaPath, Test-WingetPackageId,
Test-SnapName, Test-FlatpakAppId, Test-AptPackageName, Read-PasswordFile, Resolve-ConfigRelativePath, Write-ValidationReport, Test-IsWindowsHost,
Get-EditDistance, Initialize-UsbDisk
