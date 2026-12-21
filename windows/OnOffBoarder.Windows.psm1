#Requires -Version 5.1
<#
    Pure helpers for building an unattended Windows install USB.
    Nothing in this module touches disks, so it can be tested on any OS.
#>

Set-StrictMode -Version Latest

$script:Defaults = @{
    computerName         = '*'
    architecture         = 'amd64'
    edition              = ''
    imageIndex           = 0
    productKey           = ''
    organization         = ''
    timeZone             = 'W. Europe Standard Time'
    bypassHardwareChecks = $false
    locale               = @{
        uiLanguage   = 'en-US'
        inputLocale  = 'en-US'
        systemLocale = 'en-US'
        userLocale   = 'en-US'
    }
    account              = @{
        name                = 'localadmin'
        password            = ''
        passwordFile        = ''
        autoLogon           = $true
        forcePasswordChange = $false
        builtInAdministrator = $false
    }
    join                 = @{
        type     = 'none'
        domain   = ''
        user     = ''
        password = ''
    }
    setupScript          = @{
        url       = ''
        sha256    = ''
        arguments = ''
    }
    disk                 = @{
        wipe = $false
        id   = 0
    }
    apps                 = @()
    updates              = @{
        windowsUpdate       = $true
        includeDrivers      = $false
        maxRounds           = 5
        offlinePackagesPath = ''
    }
}

$script:PayloadFolder = 'OnOffBoarder'
$script:TemplatePath = Join-Path $PSScriptRoot 'autounattend.template.xml'
$script:CatalogPath = Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'catalog') 'windows-apps.json'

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

function ConvertTo-OnOffBoarderConfig {
    <#
    .SYNOPSIS
        Merges a parsed config object with defaults and validates it.
        Returns a hashtable. Throws one error listing every problem found.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$InputObject)

    $d = $script:Defaults
    $locIn = Get-PropertyValue $InputObject 'locale' $null
    $accIn = Get-PropertyValue $InputObject 'account' $null
    $diskIn = Get-PropertyValue $InputObject 'disk' $null
    $updIn = Get-PropertyValue $InputObject 'updates' $null
    $joinIn = Get-PropertyValue $InputObject 'join' $null
    $setupIn = Get-PropertyValue $InputObject 'setupScript' $null

    $cfg = @{
        computerName         = [string](Get-PropertyValue $InputObject 'computerName' $d.computerName)
        architecture         = [string](Get-PropertyValue $InputObject 'architecture' $d.architecture)
        edition              = [string](Get-PropertyValue $InputObject 'edition' $d.edition)
        imageIndex           = Get-PropertyValue $InputObject 'imageIndex' $d.imageIndex
        productKey           = [string](Get-PropertyValue $InputObject 'productKey' $d.productKey)
        organization         = [string](Get-PropertyValue $InputObject 'organization' $d.organization)
        timeZone             = [string](Get-PropertyValue $InputObject 'timeZone' $d.timeZone)
        bypassHardwareChecks = Get-PropertyValue $InputObject 'bypassHardwareChecks' $d.bypassHardwareChecks
        locale               = @{
            uiLanguage   = [string](Get-PropertyValue $locIn 'uiLanguage' $d.locale.uiLanguage)
            inputLocale  = [string](Get-PropertyValue $locIn 'inputLocale' $d.locale.inputLocale)
            systemLocale = [string](Get-PropertyValue $locIn 'systemLocale' $d.locale.systemLocale)
            userLocale   = [string](Get-PropertyValue $locIn 'userLocale' $d.locale.userLocale)
        }
        account              = @{
            name                = [string](Get-PropertyValue $accIn 'name' $d.account.name)
            password            = [string](Get-PropertyValue $accIn 'password' $d.account.password)
            passwordFile        = [string](Get-PropertyValue $accIn 'passwordFile' $d.account.passwordFile)
            autoLogon           = Get-PropertyValue $accIn 'autoLogon' $d.account.autoLogon
            forcePasswordChange = Get-PropertyValue $accIn 'forcePasswordChange' $d.account.forcePasswordChange
            builtInAdministrator = Get-PropertyValue $accIn 'builtInAdministrator' $d.account.builtInAdministrator
        }
        join                 = @{
            type     = [string](Get-PropertyValue $joinIn 'type' $d.join.type)
            domain   = [string](Get-PropertyValue $joinIn 'domain' $d.join.domain)
            user     = [string](Get-PropertyValue $joinIn 'user' $d.join.user)
            password = [string](Get-PropertyValue $joinIn 'password' $d.join.password)
        }
        setupScript          = @{
            url       = [string](Get-PropertyValue $setupIn 'url' $d.setupScript.url)
            sha256    = [string](Get-PropertyValue $setupIn 'sha256' $d.setupScript.sha256)
            arguments = [string](Get-PropertyValue $setupIn 'arguments' $d.setupScript.arguments)
        }
        disk                 = @{
            wipe = Get-PropertyValue $diskIn 'wipe' $d.disk.wipe
            id   = Get-PropertyValue $diskIn 'id' $d.disk.id
        }
        apps                 = @()
        updates              = @{
            windowsUpdate       = Get-PropertyValue $updIn 'windowsUpdate' $d.updates.windowsUpdate
            includeDrivers      = Get-PropertyValue $updIn 'includeDrivers' $d.updates.includeDrivers
            maxRounds           = Get-PropertyValue $updIn 'maxRounds' $d.updates.maxRounds
            offlinePackagesPath = [string](Get-PropertyValue $updIn 'offlinePackagesPath' $d.updates.offlinePackagesPath)
        }
    }

    $errors = New-Object System.Collections.Generic.List[string]

    # Computer name: '*' lets Windows generate one. NetBIOS limit is 15 chars.
    if ($cfg.computerName -ne '*') {
        if ($cfg.computerName -notmatch '^[A-Za-z0-9-]{1,15}$' -or $cfg.computerName -match '^[0-9]+$') {
            $errors.Add("computerName '$($cfg.computerName)' must be '*' or 1-15 letters, digits or hyphens, and not only digits.")
        }
    }

    if ($cfg.architecture -notin @('amd64', 'arm64')) {
        $errors.Add("architecture must be 'amd64' or 'arm64', got '$($cfg.architecture)'.")
    }

    if ($cfg.productKey -and $cfg.productKey -notmatch '^([A-Z0-9]{5}-){4}[A-Z0-9]{5}$') {
        $errors.Add('productKey must look like XXXXX-XXXXX-XXXXX-XXXXX-XXXXX, or be empty.')
    }

    if ([string]::IsNullOrWhiteSpace($cfg.timeZone)) {
        $errors.Add('timeZone must not be empty (for example "W. Europe Standard Time").')
    }

    foreach ($key in @('uiLanguage', 'inputLocale', 'systemLocale', 'userLocale')) {
        if ($cfg.locale[$key] -notmatch '^[a-zA-Z]{2,3}(-[a-zA-Z0-9]{2,8})*$') {
            $errors.Add("locale.$key '$($cfg.locale[$key])' is not a valid locale name such as sv-SE.")
        }
    }

    # Local account names: max 20 chars, none of "/\[]:;|=,+*?<>@ and not only dots/spaces.
    $name = $cfg.account.name
    if ([string]::IsNullOrWhiteSpace($name) -or $name.Length -gt 20 -or $name -match '["/\\\[\]:;|=,+*?<>@]' -or $name -match '^[. ]+$') {
        $errors.Add("account.name '$name' must be 1-20 characters and must not contain `"/\[]:;|=,+*?<>@.")
    }

    foreach ($flag in @(
            @{ Name = 'bypassHardwareChecks'; Value = $cfg.bypassHardwareChecks },
            @{ Name = 'account.autoLogon'; Value = $cfg.account.autoLogon },
            @{ Name = 'account.forcePasswordChange'; Value = $cfg.account.forcePasswordChange },
            @{ Name = 'account.builtInAdministrator'; Value = $cfg.account.builtInAdministrator },
            @{ Name = 'disk.wipe'; Value = $cfg.disk.wipe },
            @{ Name = 'updates.windowsUpdate'; Value = $cfg.updates.windowsUpdate },
            @{ Name = 'updates.includeDrivers'; Value = $cfg.updates.includeDrivers })) {
        if ($flag.Value -isnot [bool]) {
            $errors.Add("$($flag.Name) must be true or false.")
        }
    }

    $index = $cfg.imageIndex
    if (-not ($index -is [int] -or $index -is [long]) -or $index -lt 0) {
        $errors.Add('imageIndex must be a whole number, 0 or higher.')
    }
    elseif ($index -gt 0 -and $cfg.edition) {
        $errors.Add('Set edition or imageIndex, not both.')
    }

    switch ($cfg.join.type) {
        'none' { }
        'domain' {
            if ($cfg.join.domain -notmatch '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$') { $errors.Add("join.domain '$($cfg.join.domain)' is not a domain name.") }
            if (-not $cfg.join.user -or -not $cfg.join.password) { $errors.Add('join.user and join.password are needed to join a domain.') }
        }
        'entra' {
            # Setup skips the sign-in page of OOBE when it has created a local account.
            if ($cfg.account.builtInAdministrator -isnot [bool] -or -not $cfg.account.builtInAdministrator) {
                $errors.Add("join.type 'entra' needs account.builtInAdministrator: true, so that the user can sign in with their work account.")
            }
        }
        default { $errors.Add("join.type must be 'none', 'domain' or 'entra', got '$($cfg.join.type)'.") }
    }

    $setup = $cfg.setupScript
    if ($setup.url) {
        if ($setup.url -notmatch '^https?://[A-Za-z0-9._~:/?&=%-]+$') { $errors.Add("setupScript.url '$($setup.url)' is not a plain http(s) address.") }
        if ($setup.sha256 -notmatch '^[0-9a-fA-F]{64}$') { $errors.Add('setupScript.sha256 must be the SHA-256 of the script (64 hexadecimal digits).') }
        if ($setup.arguments -notmatch '^[A-Za-z0-9 ._:/=-]*$') { $errors.Add('setupScript.arguments may only have letters, digits, spaces and ._:/=-') }
    }
    elseif ($setup.sha256 -or $setup.arguments) {
        $errors.Add('setupScript.url is missing.')
    }

    if ($cfg.account.password -and $cfg.account.passwordFile) {
        $errors.Add('Set account.password or account.passwordFile, not both.')
    }

    if (-not ($cfg.disk.id -is [int] -or $cfg.disk.id -is [long]) -or $cfg.disk.id -lt 0) {
        $errors.Add('disk.id must be a whole number, 0 or higher.')
    }
    else {
        $cfg.disk.id = [int]$cfg.disk.id
    }

    $rounds = $cfg.updates.maxRounds
    if (-not ($rounds -is [int] -or $rounds -is [long]) -or $rounds -lt 1 -or $rounds -gt 20) {
        $errors.Add('updates.maxRounds must be a whole number from 1 to 20.')
    }
    else {
        $cfg.updates.maxRounds = [int]$rounds
    }

    $appsIn = @(Get-PropertyValue $InputObject 'apps' @())
    $apps = New-Object System.Collections.Generic.List[hashtable]
    $i = 0
    foreach ($app in $appsIn) {
        if ($null -eq $app) { $i++; continue }
        $enabled = $true
        if ($app -is [string]) {
            $id = $app; $source = 'winget'
        }
        else {
            $id = [string](Get-PropertyValue $app 'id' '')
            $source = [string](Get-PropertyValue $app 'source' 'winget')
            $enabled = Get-PropertyValue $app 'enabled' $true
        }
        if ($enabled -isnot [bool]) {
            $errors.Add("apps[$i] enabled must be true or false, got '$enabled'.")
        }
        elseif ($id -notmatch '^[A-Za-z0-9][A-Za-z0-9._+\-]*$') {
            $errors.Add("apps[$i] has an invalid winget id '$id'.")
        }
        elseif ($source -notin @('winget', 'msstore')) {
            $errors.Add("apps[$i] source must be 'winget' or 'msstore', got '$source'.")
        }
        elseif ($enabled) {
            # Apps with "enabled": false stay in the config as a menu but are not installed.
            $apps.Add(@{ id = $id; source = $source })
        }
        $i++
    }
    $cfg.apps = $apps.ToArray()

    # Apps and updates run when the local administrator signs in for the first time.
    # With the built-in account nobody does, so the organization's own tools have to.
    if ($cfg.account.builtInAdministrator -eq $true) {
        if ($cfg.account.autoLogon -eq $true) { $errors.Add('account.builtInAdministrator needs account.autoLogon: false.') }
        if ($cfg.account.forcePasswordChange -eq $true) { $errors.Add('account.builtInAdministrator needs account.forcePasswordChange: false.') }
        if ($cfg.apps.Count -gt 0) { $errors.Add('account.builtInAdministrator: apps cannot be installed by the stick, because no local account signs in. Leave apps empty.') }
        if ($cfg.updates.windowsUpdate -eq $true -or $cfg.updates.offlinePackagesPath) { $errors.Add('account.builtInAdministrator: updates cannot be installed by the stick, because no local account signs in. Set updates.windowsUpdate to false.') }
    }

    if ($errors.Count -gt 0) {
        throw ("Invalid OnOffBoarder config:`n - " + ($errors -join "`n - "))
    }
    return $cfg
}

function Read-OnOffBoarderConfig {
    <#
    .SYNOPSIS
        Reads a JSON config file and returns a validated hashtable.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Config file not found: $Path"
    }
    $raw = Get-Content -LiteralPath $Path -Raw
    try {
        $obj = $raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Config file $Path is not valid JSON: $($_.Exception.Message)"
    }
    $cfg = ConvertTo-OnOffBoarderConfig -InputObject $obj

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

function Get-OfflineUpdatePackages {
    <#
    .SYNOPSIS
        Lists the .msu and .cab files in updates.offlinePackagesPath, in name order
        (the order they are applied in). Returns nothing when no folder is set.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Config)
    $path = $Config.updates.offlinePackagesPath
    if (-not $path) { return @() }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        throw "updates.offlinePackagesPath folder not found: $path"
    }
    $files = Get-ChildItem -LiteralPath $path -File |
        Where-Object { $_.Extension -in @('.msu', '.cab') } |
        Sort-Object Name
    return @($files)
}

function Test-UpdatesEnabled {
    param([Parameter(Mandatory)][hashtable]$Config)
    return [bool]($Config.updates.windowsUpdate -or $Config.updates.offlinePackagesPath)
}

function Get-UpdatesManifestJson {
    <#
    .SYNOPSIS
        Returns the updates.json content that Install-Updates.ps1 reads on the new PC.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Config)
    $u = $Config.updates
    return (ConvertTo-Json -InputObject ([ordered]@{
                windowsUpdate  = [bool]$u.windowsUpdate
                includeDrivers = [bool]$u.includeDrivers
                maxRounds      = [int]$u.maxRounds
            }))
}

function ConvertTo-UnattendPassword {
    <#
    .SYNOPSIS
        Encodes a password the way Windows SIM does (PlainText=false).
        This is base64, not encryption: anyone with the USB can decode it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Password,
        [ValidateSet('Password', 'AdministratorPassword')][string]$Kind = 'Password'
    )
    $bytes = [System.Text.Encoding]::Unicode.GetBytes($Password + $Kind)
    return [Convert]::ToBase64String($bytes)
}

function Get-SecureStringText {
    param([Parameter(Mandatory)][securestring]$SecureString)
    return ([System.Net.NetworkCredential]::new('', $SecureString)).Password
}

function New-UnattendXml {
    <#
    .SYNOPSIS
        Builds autounattend.xml content from a validated config hashtable.
    .PARAMETER Password
        Overrides config.account.password (for example from a prompt).
    .PARAMETER BuildInfo
        Build description from Get-OnOffBoarderBuildInfo, shown in a comment.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [securestring]$Password,
        [System.Collections.IDictionary]$BuildInfo
    )

    $plain = $Config.account.password
    if ($PSBoundParameters.ContainsKey('Password')) {
        $plain = Get-SecureStringText $Password
    }

    # First logon, in this order:
    #  1. remove the auto logon password that Windows leaves in the registry
    #  2. apps (winget needs the user session)
    #  3. updates, which may restart the PC and carry on as a startup task
    #  4. the install receipt (written again when the updates finish)
    #  5. optionally make the user pick a new password at the next sign-in
    $folder = "C:\$($script:PayloadFolder)"
    $ps = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File'
    $firstLogonCmds = New-Object System.Collections.Generic.List[hashtable]
    if ($Config.account.autoLogon) {
        $firstLogonCmds.Add(@{
                CommandLine = 'reg.exe delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v DefaultPassword /f'
                Description = 'OnOffBoarder: remove the auto logon password from the registry'
            })
    }
    if (@($Config.apps).Count -gt 0) {
        $firstLogonCmds.Add(@{ CommandLine = "$ps $folder\Install-Apps.ps1"; Description = 'OnOffBoarder: install apps with winget' })
    }
    if (Test-UpdatesEnabled -Config $Config) {
        $firstLogonCmds.Add(@{ CommandLine = "$ps $folder\Install-Updates.ps1"; Description = 'OnOffBoarder: install Windows updates' })
    }
    $firstLogonCmds.Add(@{ CommandLine = "$ps $folder\Write-InstallReceipt.ps1"; Description = 'OnOffBoarder: write the install receipt' })
    if ($Config.account.forcePasswordChange) {
        $firstLogonCmds.Add(@{
                CommandLine = "net.exe user `"$($Config.account.name)`" /logonpasswordchg:yes"
                Description = 'OnOffBoarder: ask for a new password at the next sign-in'
            })
    }
    if ($Config.account.builtInAdministrator) { $firstLogonCmds.Clear() }
    $order = 1
    $firstLogon = @(foreach ($c in $firstLogonCmds) {
            @{ order = $order; commandLine = $c.CommandLine; description = $c.Description }
            $order++
        })

    $generatedBy = 'Generated by OnOffBoarder.'
    if ($BuildInfo) { $generatedBy = "Generated by $(Format-BuildLine $BuildInfo)." }

    $values = @{
        generatedBy          = $generatedBy -replace '--', '- -'
        architecture         = $Config.architecture
        uiLanguage           = $Config.locale.uiLanguage
        inputLocale          = $Config.locale.inputLocale
        systemLocale         = $Config.locale.systemLocale
        userLocale           = $Config.locale.userLocale
        bypassHardwareChecks = $Config.bypassHardwareChecks
        wipeDisk             = $Config.disk.wipe
        diskId               = $Config.disk.id
        edition              = $Config.edition
        imageIndex           = $Config.imageIndex
        productKey           = $Config.productKey
        organization         = $Config.organization
        computerName         = $Config.computerName
        timeZone             = $Config.timeZone
        joinDomain           = ''
        joinUser             = $Config.join.user
        joinPassword         = $Config.join.password
        joinEntra            = ($Config.join.type -eq 'entra')
        setupUrl             = $Config.setupScript.url
        setupSha256          = $Config.setupScript.sha256.ToUpperInvariant()
        setupArguments       = $Config.setupScript.arguments
        administratorPassword = ''
        localAccount         = ''
        accountPassword      = ''
        autoLogon            = $Config.account.autoLogon
        firstLogon           = $firstLogon
    }
    if ($Config.join.type -eq 'domain') { $values.joinDomain = $Config.join.domain }
    if ($Config.account.builtInAdministrator) {
        $values.administratorPassword = ConvertTo-UnattendPassword -Password $plain -Kind AdministratorPassword
    }
    else {
        $values.localAccount = $Config.account.name
        $values.accountPassword = ConvertTo-UnattendPassword -Password $plain
    }
    return (Expand-AnswerTemplate -Template (Get-Content -LiteralPath $script:TemplatePath -Raw -Encoding UTF8) -Values $values)
}

function Test-TemplateValue {
    # What counts as set in {{#if}}: not empty, false, 0 or an empty list.
    param($Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return $Value }
    if ($Value -is [int] -or $Value -is [long]) { return ($Value -ne 0) }
    if ($Value -is [array]) { return ($Value.Count -gt 0) }
    return ([string]$Value -ne '')
}

function Expand-AnswerTemplate {
    <#
    .SYNOPSIS
        Fills in windows/autounattend.template.xml.
    .DESCRIPTION
        The template is shared with other projects, which fill it in with their
        own code, so the syntax is small. On lines of their own:
          {{#if name}} ... {{/if}}          kept when the value is set
          {{#unless name}} ... {{/unless}}  kept when it is not
          {{#each name}} ... {{/each}}      repeated for each item, with the item's values
        and {{name}} anywhere else is the value, escaped for XML. A name without
        a value is an error.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Template,
        [Parameter(Mandatory)][hashtable]$Values
    )
    $lines = ($Template -replace "`r`n", "`n").TrimEnd("`n") -split "`n"
    return ((Expand-TemplateLines -Lines $lines -Values $Values) -join "`n") + "`n"
}

function Expand-TemplateLines {
    param([AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines, [hashtable]$Values)
    $out = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -notmatch '^\s*\{\{#(if|unless|each) (\w+)\}\}\s*$') {
            $out.Add([regex]::Replace($Lines[$i], '\{\{(.*?)\}\}', {
                        param($m)
                        $name = $m.Groups[1].Value
                        if (-not $Values.ContainsKey($name)) { throw "The answer file template uses the unknown value '$name'." }
                        [System.Security.SecurityElement]::Escape([string]$Values[$name])
                    }))
            continue
        }
        $kind = $Matches[1]; $name = $Matches[2]
        if (-not $Values.ContainsKey($name)) { throw "The answer file template uses the unknown value '$name'." }
        # Find the end of this block; blocks can be nested.
        $depth = 1; $start = $i + 1
        while ($depth -gt 0) {
            $i++
            if ($i -ge $Lines.Count) { throw "The answer file template has no end for {{#$kind $name}}." }
            if ($Lines[$i] -match '^\s*\{\{#') { $depth++ }
            elseif ($Lines[$i] -match '^\s*\{\{/') { $depth-- }
        }
        $body = @()
        if ($i -gt $start) { $body = @($Lines[$start..($i - 1)]) }
        $value = $Values[$name]
        if ($kind -eq 'each') {
            foreach ($item in @($value)) {
                $scope = $Values.Clone()
                foreach ($k in $item.Keys) { $scope[$k] = $item[$k] }
                foreach ($l in @(Expand-TemplateLines -Lines $body -Values $scope)) { $out.Add($l) }
            }
        }
        elseif ((Test-TemplateValue $value) -eq ($kind -eq 'if')) {
            foreach ($l in @(Expand-TemplateLines -Lines $body -Values $Values)) { $out.Add($l) }
        }
    }
    return $out.ToArray()
}

function Get-AppCatalog {
    <#
    .SYNOPSIS
        The apps to choose from, from catalog/windows-apps.json: id, name,
        category and scope (machine or user).
    #>
    [CmdletBinding()]
    param([string]$Path = $script:CatalogPath)
    return @((Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json).apps)
}

function Select-CatalogApps {
    <#
    .SYNOPSIS
        Turns an answer such as "1 3-5 Foo.Bar -2" into winget apps. Numbers are
        positions in the catalog, anything else is a winget id, and a leading
        minus takes an app away. Selected holds the apps that were chosen before.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][array]$Catalog,
        [AllowEmptyCollection()][array]$Selected = @(),
        [AllowEmptyString()][string]$Answer = ''
    )
    $list = New-Object System.Collections.Generic.List[hashtable]
    foreach ($a in $Selected) { $list.Add($a) }
    foreach ($word in @($Answer -split '[\s,]+' | Where-Object { $_ })) {
        $remove = $word.StartsWith('-')
        $what = $word.TrimStart('-')
        $ids = @($what)
        if ($what -match '^(\d{1,4})(?:-(\d{1,4}))?$') {
            $from = [int]$Matches[1]; $to = $from
            if ($Matches.ContainsKey(2)) { $to = [int]$Matches[2] }
            if ($from -lt 1 -or $to -gt $Catalog.Count -or $from -gt $to) { throw "'$word' is not in the list (1-$($Catalog.Count))." }
            $ids = @($Catalog[($from - 1)..($to - 1)] | ForEach-Object { $_.id })
        }
        elseif ($what -notmatch '^[A-Za-z0-9][A-Za-z0-9._+\-]*$') { throw "'$word' is not a number or a winget id." }
        foreach ($id in $ids) {
            $old = @($list | Where-Object { $_.id -eq $id })
            if ($remove) { foreach ($o in $old) { [void]$list.Remove($o) } }
            elseif ($old.Count -eq 0) { $list.Add(@{ id = $id; source = 'winget' }) }
        }
    }
    return $list.ToArray()
}

function Get-AppsManifestJson {
    <#
    .SYNOPSIS
        Returns the apps.json content that Install-Apps.ps1 reads on the new PC.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Config)
    $list = @($Config.apps | ForEach-Object { [ordered]@{ id = $_.id; source = $_.source } })
    return (ConvertTo-Json -InputObject $list -Depth 3)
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

function Get-StickInfoJson {
    <#
    .SYNOPSIS
        Content of onoffboarder-stick.json (root of the stick) and build.json
        (C:\OnOffBoarder on the new PC): what the stick was built with. The
        install receipt finds the stick by this file and saves a copy there.
    #>
    [CmdletBinding()]
    param([System.Collections.IDictionary]$BuildInfo)
    $info = [ordered]@{ tool = 'OnOffBoarder' }
    if ($BuildInfo) { foreach ($k in $BuildInfo.Keys) { $info[$k] = $BuildInfo[$k] } }
    $info['receiptsFolder'] = 'receipts'
    return (ConvertTo-Json -InputObject $info)
}

function Write-Utf8File {
    param([string]$Path, [string]$Content)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function Write-OnOffBoarderPayload {
    <#
    .SYNOPSIS
        Writes autounattend.xml and the first-logon app installer to the root of
        a Windows install medium (a USB stick, or a folder for testing).
    .DESCRIPTION
        Layout written under -Destination:
          autounattend.xml
          sources\$OEM$\$1\OnOffBoarder\Install-Apps.ps1   (copied to C:\OnOffBoarder by Setup)
          sources\$OEM$\$1\OnOffBoarder\apps.json
          sources\$OEM$\$1\OnOffBoarder\Install-Updates.ps1
          sources\$OEM$\$1\OnOffBoarder\updates.json
          sources\$OEM$\$1\OnOffBoarder\updates\*.msu|*.cab   (only with updates.offlinePackagesPath)
          sources\$OEM$\$1\OnOffBoarder\Write-InstallReceipt.ps1
          sources\$OEM$\$1\OnOffBoarder\build.json          what the stick was built with
          onoffboarder-stick.json                             the same, and marks the stick for receipts
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$Destination,
        [securestring]$Password,
        [System.Collections.IDictionary]$BuildInfo
    )

    $xmlArgs = @{ Config = $Config }
    if ($PSBoundParameters.ContainsKey('Password')) { $xmlArgs.Password = $Password }
    if ($BuildInfo) { $xmlArgs.BuildInfo = $BuildInfo }

    Write-Utf8File -Path (Join-Path $Destination 'autounattend.xml') -Content (New-UnattendXml @xmlArgs)

    $oem = Join-Path (Join-Path (Join-Path (Join-Path $Destination 'sources') '$OEM$') '$1') $script:PayloadFolder
    Write-Utf8File -Path (Join-Path $oem 'apps.json') -Content (Get-AppsManifestJson -Config $Config)

    $installer = Join-Path (Join-Path $PSScriptRoot 'payload') 'Install-Apps.ps1'
    Copy-Item -LiteralPath $installer -Destination (Join-Path $oem 'Install-Apps.ps1') -Force

    Write-Utf8File -Path (Join-Path $oem 'updates.json') -Content (Get-UpdatesManifestJson -Config $Config)
    $updater = Join-Path (Join-Path $PSScriptRoot 'payload') 'Install-Updates.ps1'
    Copy-Item -LiteralPath $updater -Destination (Join-Path $oem 'Install-Updates.ps1') -Force

    $receipt = Join-Path (Join-Path $PSScriptRoot 'payload') 'Write-InstallReceipt.ps1'
    Copy-Item -LiteralPath $receipt -Destination (Join-Path $oem 'Write-InstallReceipt.ps1') -Force

    $stickInfo = Get-StickInfoJson -BuildInfo $BuildInfo
    Write-Utf8File -Path (Join-Path $oem 'build.json') -Content $stickInfo
    Write-Utf8File -Path (Join-Path $Destination 'onoffboarder-stick.json') -Content $stickInfo

    $packages = @(Get-OfflineUpdatePackages -Config $Config)
    if ($packages.Count -gt 0) {
        $pkgDir = Join-Path $oem 'updates'
        New-Item -ItemType Directory -Path $pkgDir -Force | Out-Null
        foreach ($pkg in $packages) {
            Write-Verbose "Copying offline update $($pkg.Name)"
            Copy-Item -LiteralPath $pkg.FullName -Destination (Join-Path $pkgDir $pkg.Name) -Force
        }
    }

    return $oem
}

Export-ModuleMember -Function ConvertTo-OnOffBoarderConfig, Read-OnOffBoarderConfig, ConvertTo-UnattendPassword,
New-UnattendXml, Get-AppsManifestJson, Get-UpdatesManifestJson, Get-OfflineUpdatePackages, Write-OnOffBoarderPayload,
Get-StickInfoJson, Expand-AnswerTemplate, Get-AppCatalog, Select-CatalogApps
