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
    productKey           = ''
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

    $cfg = @{
        computerName         = [string](Get-PropertyValue $InputObject 'computerName' $d.computerName)
        architecture         = [string](Get-PropertyValue $InputObject 'architecture' $d.architecture)
        edition              = [string](Get-PropertyValue $InputObject 'edition' $d.edition)
        productKey           = [string](Get-PropertyValue $InputObject 'productKey' $d.productKey)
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
            @{ Name = 'disk.wipe'; Value = $cfg.disk.wipe },
            @{ Name = 'updates.windowsUpdate'; Value = $cfg.updates.windowsUpdate },
            @{ Name = 'updates.includeDrivers'; Value = $cfg.updates.includeDrivers })) {
        if ($flag.Value -isnot [bool]) {
            $errors.Add("$($flag.Name) must be true or false.")
        }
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

    $e = { param($s) [System.Security.SecurityElement]::Escape([string]$s) }

    $plain = $Config.account.password
    if ($PSBoundParameters.ContainsKey('Password')) {
        $plain = Get-SecureStringText $Password
    }
    $encodedPassword = ConvertTo-UnattendPassword -Password $plain

    $arch = $Config.architecture
    $common = "processorArchitecture=`"$arch`" publicKeyToken=`"31bf3856ad364e35`" language=`"neutral`" versionScope=`"nonSxS`""
    $loc = $Config.locale
    $user = & $e $Config.account.name

    # --- windowsPE: hardware check bypass (Windows 11 on unsupported PCs)
    $runSync = ''
    if ($Config.bypassHardwareChecks) {
        $order = 1
        $cmds = foreach ($v in 'BypassTPMCheck', 'BypassSecureBootCheck', 'BypassRAMCheck') {
            @"
                <RunSynchronousCommand wcm:action="add">
                    <Order>$order</Order>
                    <Path>reg.exe add HKLM\SYSTEM\Setup\LabConfig /v $v /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
"@
            $order++
        }
        $runSync = "            <RunSynchronous>`n" + ($cmds -join "`n") + "`n            </RunSynchronous>`n"
    }

    # --- windowsPE: disk layout. Without it, Setup asks which disk to use.
    $diskXml = ''
    $installTo = ''
    if ($Config.disk.wipe) {
        $diskId = [int]$Config.disk.id
        $diskXml = @"
            <DiskConfiguration>
                <Disk wcm:action="add">
                    <DiskID>$diskId</DiskID>
                    <WillWipeDisk>true</WillWipeDisk>
                    <CreatePartitions>
                        <CreatePartition wcm:action="add"><Order>1</Order><Type>EFI</Type><Size>300</Size></CreatePartition>
                        <CreatePartition wcm:action="add"><Order>2</Order><Type>MSR</Type><Size>16</Size></CreatePartition>
                        <CreatePartition wcm:action="add"><Order>3</Order><Type>Primary</Type><Extend>true</Extend></CreatePartition>
                    </CreatePartitions>
                    <ModifyPartitions>
                        <ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Format>FAT32</Format><Label>System</Label></ModifyPartition>
                        <ModifyPartition wcm:action="add"><Order>2</Order><PartitionID>2</PartitionID></ModifyPartition>
                        <ModifyPartition wcm:action="add"><Order>3</Order><PartitionID>3</PartitionID><Format>NTFS</Format><Label>Windows</Label><Letter>C</Letter></ModifyPartition>
                    </ModifyPartitions>
                </Disk>
                <WillShowUI>OnError</WillShowUI>
            </DiskConfiguration>

"@
        $installTo = @"
                    <InstallTo>
                        <DiskID>$diskId</DiskID>
                        <PartitionID>3</PartitionID>
                    </InstallTo>

"@
    }

    $installFrom = ''
    if ($Config.edition) {
        $installFrom = @"
                    <InstallFrom>
                        <MetaData wcm:action="add">
                            <Key>/IMAGE/NAME</Key>
                            <Value>$(& $e $Config.edition)</Value>
                        </MetaData>
                    </InstallFrom>

"@
    }

    $autoLogon = ''
    if ($Config.account.autoLogon) {
        $autoLogon = @"
            <AutoLogon>
                <Enabled>true</Enabled>
                <LogonCount>1</LogonCount>
                <Username>$user</Username>
                <Password>
                    <Value>$encodedPassword</Value>
                    <PlainText>false</PlainText>
                </Password>
            </AutoLogon>

"@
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
    $order = 1
    $items = foreach ($c in $firstLogonCmds) {
        @"
                <SynchronousCommand wcm:action="add">
                    <Order>$order</Order>
                    <CommandLine>$(& $e $c.CommandLine)</CommandLine>
                    <Description>$(& $e $c.Description)</Description>
                    <RequiresUserInput>false</RequiresUserInput>
                </SynchronousCommand>
"@
        $order++
    }
    $firstLogon = "            <FirstLogonCommands>`n" + ($items -join "`n") + "`n            </FirstLogonCommands>`n"

    $generatedBy = 'OnOffBoarder'
    if ($BuildInfo) { $generatedBy = & $e (Format-BuildLine $BuildInfo) }

    $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<!-- Generated by $($generatedBy -replace '--', '- -'). Passwords are base64 encoded, not encrypted. -->
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
    <settings pass="windowsPE">
        <component name="Microsoft-Windows-International-Core-WinPE" $common>
            <SetupUILanguage>
                <UILanguage>$(& $e $loc.uiLanguage)</UILanguage>
            </SetupUILanguage>
            <InputLocale>$(& $e $loc.inputLocale)</InputLocale>
            <SystemLocale>$(& $e $loc.systemLocale)</SystemLocale>
            <UILanguage>$(& $e $loc.uiLanguage)</UILanguage>
            <UserLocale>$(& $e $loc.userLocale)</UserLocale>
        </component>
        <component name="Microsoft-Windows-Setup" $common>
$runSync$diskXml            <ImageInstall>
                <OSImage>
$installFrom$installTo                    <WillShowUI>OnError</WillShowUI>
                </OSImage>
            </ImageInstall>
            <UserData>
                <ProductKey>
                    <Key>$(& $e $Config.productKey)</Key>
                    <WillShowUI>OnError</WillShowUI>
                </ProductKey>
                <AcceptEula>true</AcceptEula>
            </UserData>
        </component>
    </settings>
    <settings pass="specialize">
        <component name="Microsoft-Windows-Shell-Setup" $common>
            <ComputerName>$(& $e $Config.computerName)</ComputerName>
            <TimeZone>$(& $e $Config.timeZone)</TimeZone>
        </component>
    </settings>
    <settings pass="oobeSystem">
        <component name="Microsoft-Windows-International-Core" $common>
            <InputLocale>$(& $e $loc.inputLocale)</InputLocale>
            <SystemLocale>$(& $e $loc.systemLocale)</SystemLocale>
            <UILanguage>$(& $e $loc.uiLanguage)</UILanguage>
            <UserLocale>$(& $e $loc.userLocale)</UserLocale>
        </component>
        <component name="Microsoft-Windows-Shell-Setup" $common>
            <OOBE>
                <HideEULAPage>true</HideEULAPage>
                <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
                <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
                <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
                <ProtectYourPC>3</ProtectYourPC>
            </OOBE>
            <UserAccounts>
                <LocalAccounts>
                    <LocalAccount wcm:action="add">
                        <Name>$user</Name>
                        <DisplayName>$user</DisplayName>
                        <Group>Administrators</Group>
                        <Password>
                            <Value>$encodedPassword</Value>
                            <PlainText>false</PlainText>
                        </Password>
                    </LocalAccount>
                </LocalAccounts>
            </UserAccounts>
$autoLogon$firstLogon        </component>
    </settings>
</unattend>
"@
    return $xml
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
Get-StickInfoJson
