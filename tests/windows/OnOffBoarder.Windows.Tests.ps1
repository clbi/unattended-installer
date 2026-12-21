#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'windows/OnOffBoarder.Windows.psm1') -Force
    $examplePath = Join-Path $repoRoot 'config/windows.example.json'

    function Get-TestConfig {
        param([hashtable]$Override = @{})
        $base = @{
            computerName = 'PC-01'
            account      = @{ name = 'localadmin'; password = 'P@ss w0rd!'; autoLogon = $true }
            locale       = @{ uiLanguage = 'sv-SE'; inputLocale = 'sv-SE'; systemLocale = 'sv-SE'; userLocale = 'sv-SE' }
            apps         = @('Mozilla.Firefox', @{ id = '7zip.7zip'; source = 'winget' })
        }
        foreach ($k in $Override.Keys) { $base[$k] = $Override[$k] }
        ConvertTo-OnOffBoarderConfig -InputObject ([pscustomobject]$base)
    }

    function Get-UnattendDoc {
        param([hashtable]$Config)
        $doc = [xml](New-UnattendXml -Config $Config)
        $ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
        $ns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
        return @{ Doc = $doc; Ns = $ns }
    }

    function Get-FirstLogonLines {
        param([hashtable]$Config)
        $p = Get-UnattendDoc $Config
        , @((Select-Unattend $p '//u:FirstLogonCommands/u:SynchronousCommand/u:CommandLine') | ForEach-Object { $_.InnerText })
    }

    function Select-Unattend {
        param($Parsed, [string]$XPath)
        # Return an array even for 0 or 1 matches, so .Count and [0] always work.
        , @($Parsed.Doc.SelectNodes($XPath, $Parsed.Ns))
    }
}

Describe 'Read-OnOffBoarderConfig' {
    It 'accepts the example config' {
        $cfg = Read-OnOffBoarderConfig -Path $examplePath
        $cfg.locale.uiLanguage | Should -Be 'en-US'
        $cfg.locale.userLocale | Should -Be 'sv-SE'
        $cfg.apps.Count | Should -Be 4
        $cfg.apps[3].id | Should -Be 'Microsoft.VisualStudioCode'
        $cfg.apps.id | Should -Not -Contain 'Google.Chrome'
    }

    It 'lists about 20 optional apps in the example config, all disabled' {
        $raw = Get-Content -LiteralPath $examplePath -Raw | ConvertFrom-Json
        $optional = @($raw.apps | Where-Object { $_ -isnot [string] -and $_.PSObject.Properties['enabled'] })
        $optional.Count | Should -BeGreaterOrEqual 20
        $optional | ForEach-Object { $_.enabled | Should -BeFalse }
    }

    It 'fails clearly for a missing file' {
        { Read-OnOffBoarderConfig -Path (Join-Path $TestDrive 'nope.json') } | Should -Throw '*not found*'
    }

    It 'fails clearly for broken JSON' {
        $p = Join-Path $TestDrive 'bad.json'
        Set-Content -Path $p -Value '{ "apps": [ }'
        { Read-OnOffBoarderConfig -Path $p } | Should -Throw '*not valid JSON*'
    }

    It 'fills in defaults for an empty object' {
        $p = Join-Path $TestDrive 'empty.json'
        Set-Content -Path $p -Value '{}'
        $cfg = Read-OnOffBoarderConfig -Path $p
        $cfg.computerName | Should -Be '*'
        $cfg.architecture | Should -Be 'amd64'
        $cfg.disk.wipe | Should -BeFalse
        @($cfg.apps).Count | Should -Be 0
        $cfg.updates.windowsUpdate | Should -BeTrue
        $cfg.updates.includeDrivers | Should -BeFalse
        $cfg.updates.maxRounds | Should -Be 5
        $cfg.updates.offlinePackagesPath | Should -Be ''
    }

    It 'resolves a relative offlinePackagesPath against the config folder' {
        $dir = Join-Path $TestDrive 'cfgdir'
        New-Item -ItemType Directory -Path (Join-Path $dir 'patches') -Force | Out-Null
        $p = Join-Path $dir 'windows.json'
        Set-Content -Path $p -Value '{ "updates": { "offlinePackagesPath": "patches" } }'
        $cfg = Read-OnOffBoarderConfig -Path $p
        $cfg.updates.offlinePackagesPath | Should -Be (Resolve-Path (Join-Path $dir 'patches')).Path
    }

    It 'resolves a relative passwordFile against the config folder' {
        $dir = Join-Path $TestDrive 'pwdir'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-Content -Path (Join-Path $dir 'admin.secret') -Value 'encrypted'
        $p = Join-Path $dir 'windows.json'
        Set-Content -Path $p -Value '{ "account": { "passwordFile": "admin.secret" } }'
        $cfg = Read-OnOffBoarderConfig -Path $p
        $cfg.account.passwordFile | Should -Be (Resolve-Path (Join-Path $dir 'admin.secret')).Path
        $cfg.account.forcePasswordChange | Should -BeFalse
    }

    It 'fails clearly when the passwordFile is missing' {
        $p = Join-Path $TestDrive 'nopw.json'
        Set-Content -Path $p -Value '{ "account": { "passwordFile": "nope.secret" } }'
        { Read-OnOffBoarderConfig -Path $p } | Should -Throw '*passwordFile not found*'
    }

    It 'fails clearly when the offline packages folder is missing' {
        $p = Join-Path $TestDrive 'nofolder.json'
        Set-Content -Path $p -Value '{ "updates": { "offlinePackagesPath": "does-not-exist" } }'
        { Read-OnOffBoarderConfig -Path $p } | Should -Throw '*offlinePackagesPath*not found*'
    }
}

Describe 'ConvertTo-OnOffBoarderConfig validation' {
    It 'rejects <Case>' -TestCases @(
        @{ Case = 'a too long computer name'; Override = @{ computerName = 'THISNAMEISWAYTOOLONG' }; Message = '*computerName*' }
        @{ Case = 'an all-digit computer name'; Override = @{ computerName = '12345' }; Message = '*computerName*' }
        @{ Case = 'an unknown architecture'; Override = @{ architecture = 'x86' }; Message = '*architecture*' }
        @{ Case = 'a malformed product key'; Override = @{ productKey = 'abc' }; Message = '*productKey*' }
        @{ Case = 'a bad locale'; Override = @{ locale = @{ uiLanguage = 'Swedish' } }; Message = '*locale.uiLanguage*' }
        @{ Case = 'an account name with @'; Override = @{ account = @{ name = 'me@home' } }; Message = '*account.name*' }
        @{ Case = 'a non-boolean wipe flag'; Override = @{ disk = @{ wipe = 'yes' } }; Message = '*disk.wipe*' }
        @{ Case = 'a negative disk id'; Override = @{ disk = @{ id = -1 } }; Message = '*disk.id*' }
        @{ Case = 'both password and passwordFile'; Override = @{ account = @{ name = 'localadmin'; password = 'x'; passwordFile = 'a.secret' } }; Message = '*passwordFile*not both*' }
        @{ Case = 'a non-boolean forcePasswordChange'; Override = @{ account = @{ name = 'localadmin'; forcePasswordChange = 'yes' } }; Message = '*account.forcePasswordChange*' }
        @{ Case = 'an app id with shell characters'; Override = @{ apps = @('Foo; rm -rf') }; Message = '*apps`[0`]*' }
        @{ Case = 'an unknown app source'; Override = @{ apps = @(@{ id = 'Foo.Bar'; source = 'choco' }) }; Message = '*source*' }
        @{ Case = 'a non-boolean windowsUpdate'; Override = @{ updates = @{ windowsUpdate = 'yes' } }; Message = '*updates.windowsUpdate*' }
        @{ Case = 'a non-boolean includeDrivers'; Override = @{ updates = @{ includeDrivers = 1 } }; Message = '*updates.includeDrivers*' }
        @{ Case = 'zero update rounds'; Override = @{ updates = @{ maxRounds = 0 } }; Message = '*updates.maxRounds*' }
        @{ Case = 'too many update rounds'; Override = @{ updates = @{ maxRounds = 99 } }; Message = '*updates.maxRounds*' }
    ) {
        { Get-TestConfig -Override $Override } | Should -Throw $Message
    }

    It 'reports every problem at once' {
        $err = { Get-TestConfig -Override @{ architecture = 'x86'; computerName = '1' } } | Should -Throw -PassThru
        $err.Exception.Message | Should -BeLike '*architecture*'
        $err.Exception.Message | Should -BeLike '*computerName*'
    }

    It 'normalises string and object apps' {
        $cfg = Get-TestConfig
        $cfg.apps[0].id | Should -Be 'Mozilla.Firefox'
        $cfg.apps[0].source | Should -Be 'winget'
        $cfg.apps[1].id | Should -Be '7zip.7zip'
    }

    It 'skips apps with enabled false and keeps apps with enabled true' {
        $cfg = Get-TestConfig -Override @{ apps = @(
                'Mozilla.Firefox',
                @{ id = 'Google.Chrome'; enabled = $false },
                @{ id = 'VideoLAN.VLC'; enabled = $true }
            ) }
        @($cfg.apps).Count | Should -Be 2
        $cfg.apps.id | Should -Be @('Mozilla.Firefox', 'VideoLAN.VLC')
    }

    It 'skips disabled apps read from JSON' {
        $cfg = ConvertTo-OnOffBoarderConfig -InputObject ('{ "apps": [ { "id": "Google.Chrome", "enabled": false } ] }' | ConvertFrom-Json)
        @($cfg.apps).Count | Should -Be 0
    }

    It 'rejects an enabled value that is not true or false' {
        { Get-TestConfig -Override @{ apps = @(@{ id = 'Google.Chrome'; enabled = 'no' }) } } |
            Should -Throw '*apps`[0`] enabled*'
    }

    It 'still validates the id of a disabled app' {
        { Get-TestConfig -Override @{ apps = @(@{ id = 'Foo; rm -rf'; enabled = $false }) } } |
            Should -Throw '*apps`[0`]*'
    }
}

Describe 'ConvertTo-UnattendPassword' {
    It 'matches the Windows SIM encoding' {
        # base64(UTF-16LE("P@ss w0rd!" + "Password")), computed independently.
        ConvertTo-UnattendPassword -Password 'P@ss w0rd!' | Should -Be 'UABAAHMAcwAgAHcAMAByAGQAIQBQAGEAcwBzAHcAbwByAGQA'
    }

    It 'accepts an empty password' {
        ConvertTo-UnattendPassword -Password '' | Should -Be ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('Password')))
    }
}

Describe 'New-UnattendXml' {
    It 'produces well-formed XML with the three passes' {
        $p = Get-UnattendDoc (Get-TestConfig)
        $passes = @((Select-Unattend $p '/u:unattend/u:settings') | ForEach-Object { $_.pass })
        $passes | Should -Be @('windowsPE', 'specialize', 'oobeSystem')
    }

    It 'sets locale, time zone and computer name' {
        $cfg = Get-TestConfig -Override @{ timeZone = 'GMT Standard Time' }
        $p = Get-UnattendDoc $cfg
        (Select-Unattend $p '//u:SetupUILanguage/u:UILanguage')[0].InnerText | Should -Be 'sv-SE'
        (Select-Unattend $p '//u:settings[@pass="specialize"]//u:ComputerName')[0].InnerText | Should -Be 'PC-01'
        (Select-Unattend $p '//u:settings[@pass="specialize"]//u:TimeZone')[0].InnerText | Should -Be 'GMT Standard Time'
    }

    It 'uses the configured architecture on every component' {
        $p = Get-UnattendDoc (Get-TestConfig -Override @{ architecture = 'arm64' })
        $arches = @((Select-Unattend $p '//u:component') | ForEach-Object { $_.processorArchitecture } | Sort-Object -Unique)
        $arches | Should -Be @('arm64')
    }

    It 'creates the local admin account with an encoded password' {
        $p = Get-UnattendDoc (Get-TestConfig)
        (Select-Unattend $p '//u:LocalAccount/u:Name')[0].InnerText | Should -Be 'localadmin'
        (Select-Unattend $p '//u:LocalAccount/u:Group')[0].InnerText | Should -Be 'Administrators'
        (Select-Unattend $p '//u:LocalAccount/u:Password/u:PlainText')[0].InnerText | Should -Be 'false'
        (Select-Unattend $p '//u:LocalAccount/u:Password/u:Value')[0].InnerText | Should -Be 'UABAAHMAcwAgAHcAMAByAGQAIQBQAGEAcwBzAHcAbwByAGQA'
        (Select-Unattend $p '//u:AutoLogon/u:Password/u:Value')[0].InnerText | Should -Be 'UABAAHMAcwAgAHcAMAByAGQAIQBQAGEAcwBzAHcAbwByAGQA'
        (New-UnattendXml -Config (Get-TestConfig)) | Should -Not -BeLike '*P@ss w0rd!*'
    }

    It 'lets -Password override the config password' {
        $secure = ConvertTo-SecureString 'Other1!' -AsPlainText -Force
        $doc = [xml](New-UnattendXml -Config (Get-TestConfig) -Password $secure)
        $ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
        $ns.AddNamespace('u', 'urn:schemas-microsoft-com:unattend')
        $doc.SelectSingleNode('//u:LocalAccount/u:Password/u:Value', $ns).InnerText |
            Should -Be (ConvertTo-UnattendPassword -Password 'Other1!')
    }

    It 'escapes XML special characters' {
        $cfg = Get-TestConfig -Override @{ edition = 'Windows 11 Pro <N> & "Test"' }
        $p = Get-UnattendDoc $cfg
        (Select-Unattend $p '//u:InstallFrom/u:MetaData/u:Value')[0].InnerText | Should -Be 'Windows 11 Pro <N> & "Test"'
    }

    It 'only wipes a disk when disk.wipe is true' {
        $safe = Get-UnattendDoc (Get-TestConfig)
        (Select-Unattend $safe '//u:DiskConfiguration').Count | Should -Be 0
        (Select-Unattend $safe '//u:InstallTo').Count | Should -Be 0

        $wipe = Get-UnattendDoc (Get-TestConfig -Override @{ disk = @{ wipe = $true; id = 1 } })
        (Select-Unattend $wipe '//u:DiskConfiguration/u:Disk/u:DiskID')[0].InnerText | Should -Be '1'
        (Select-Unattend $wipe '//u:DiskConfiguration/u:Disk/u:WillWipeDisk')[0].InnerText | Should -Be 'true'
        (Select-Unattend $wipe '//u:InstallTo/u:DiskID')[0].InnerText | Should -Be '1'
        (Select-Unattend $wipe '//u:InstallTo/u:PartitionID')[0].InnerText | Should -Be '3'
    }

    It 'adds hardware check bypass only when asked' {
        (Select-Unattend (Get-UnattendDoc (Get-TestConfig)) '//u:RunSynchronousCommand').Count | Should -Be 0
        $p = Get-UnattendDoc (Get-TestConfig -Override @{ bypassHardwareChecks = $true })
        $cmds = @((Select-Unattend $p '//u:RunSynchronousCommand/u:Path') | ForEach-Object { $_.InnerText })
        $cmds.Count | Should -Be 3
        $cmds[0] | Should -BeLike '*LabConfig*BypassTPMCheck*'
        @((Select-Unattend $p '//u:RunSynchronousCommand/u:Order') | ForEach-Object { $_.InnerText }) | Should -Be @('1', '2', '3')
    }

    It 'runs the app installer at first logon when apps are listed' {
        $p = Get-UnattendDoc (Get-TestConfig)
        (Get-FirstLogonLines (Get-TestConfig)) | Should -Contain 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\OnOffBoarder\Install-Apps.ps1'
        (Select-Unattend $p '//u:AutoLogon/u:LogonCount')[0].InnerText | Should -Be '1'
    }

    It 'clears the auto logon password, then runs apps, updates and the receipt, in order' {
        $p = Get-UnattendDoc (Get-TestConfig)
        $lines = Get-FirstLogonLines (Get-TestConfig)
        $lines.Count | Should -Be 4
        $lines[0] | Should -BeLike 'reg.exe delete "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v DefaultPassword /f'
        $lines[1] | Should -BeLike '*Install-Apps.ps1*'
        $lines[2] | Should -BeLike '*C:\OnOffBoarder\Install-Updates.ps1*'
        $lines[3] | Should -BeLike '*C:\OnOffBoarder\Write-InstallReceipt.ps1*'
        @((Select-Unattend $p '//u:FirstLogonCommands/u:SynchronousCommand/u:Order') | ForEach-Object { $_.InnerText }) | Should -Be @('1', '2', '3', '4')
    }

    It 'runs only updates and the receipt when there are no apps' {
        $lines = Get-FirstLogonLines (Get-TestConfig -Override @{ apps = @() })
        @($lines | Where-Object { $_ -like '*Install-Apps.ps1*' }).Count | Should -Be 0
        @($lines | Where-Object { $_ -like '*Install-Updates.ps1*' }).Count | Should -Be 1
        $lines[-1] | Should -BeLike '*Write-InstallReceipt.ps1*'
    }

    It 'still writes the receipt when there are no apps and updates are off' {
        $lines = Get-FirstLogonLines (Get-TestConfig -Override @{ apps = @(); updates = @{ windowsUpdate = $false } })
        @($lines | Where-Object { $_ -like '*Install-Updates.ps1*' }).Count | Should -Be 0
        $lines[-1] | Should -BeLike '*Write-InstallReceipt.ps1*'
    }

    It 'still runs the updater for offline packages when Windows Update is off' {
        $cfg = Get-TestConfig -Override @{ apps = @(); updates = @{ windowsUpdate = $false } }
        $cfg.updates.offlinePackagesPath = $TestDrive
        @((Get-FirstLogonLines $cfg) | Where-Object { $_ -like '*Install-Updates.ps1*' }).Count | Should -Be 1
    }

    It 'leaves the registry alone without auto logon' {
        $lines = Get-FirstLogonLines (Get-TestConfig -Override @{ account = @{ name = 'localadmin'; autoLogon = $false } })
        @($lines | Where-Object { $_ -like 'reg.exe*' }).Count | Should -Be 0
    }

    It 'asks for a new password at the next sign-in with forcePasswordChange, as the last step' {
        (Get-FirstLogonLines (Get-TestConfig)) | Should -Not -Contain 'net.exe user "localadmin" /logonpasswordchg:yes'
        $cfg = Get-TestConfig -Override @{ account = @{ name = 'localadmin'; password = 'x'; forcePasswordChange = $true } }
        (Get-FirstLogonLines $cfg)[-1] | Should -Be 'net.exe user "localadmin" /logonpasswordchg:yes'
    }

    It 'names the OnOffBoarder version in a comment when given build info' {
        $build = [ordered]@{ version = '9.8.7'; commit = 'abc1234'; builtAt = '2026-12-07T19:00:00Z'; config = 'windows.json' }
        $xml = New-UnattendXml -Config (Get-TestConfig) -BuildInfo $build
        $xml | Should -BeLike '*<!-- Generated by OnOffBoarder 9.8.7 (abc1234), built 2026-12-07T19:00:00Z from windows.json.*'
        { [xml]$xml } | Should -Not -Throw
    }

    It 'skips auto logon when disabled' {
        $p = Get-UnattendDoc (Get-TestConfig -Override @{ account = @{ name = 'localadmin'; autoLogon = $false } })
        (Select-Unattend $p '//u:AutoLogon').Count | Should -Be 0
    }
}

Describe 'Write-OnOffBoarderPayload' {
    It 'writes autounattend.xml and the $OEM$ payload' {
        $dest = Join-Path $TestDrive 'usb'
        $oem = Write-OnOffBoarderPayload -Config (Get-TestConfig) -Destination $dest

        Join-Path $dest 'autounattend.xml' | Should -Exist
        $oem | Should -BeLike '*sources*$OEM$*$1*OnOffBoarder'
        Join-Path $oem 'Install-Apps.ps1' | Should -Exist

        $apps = Get-Content (Join-Path $oem 'apps.json') -Raw | ConvertFrom-Json
        @($apps).Count | Should -Be 2
        $apps[0].id | Should -Be 'Mozilla.Firefox'
    }

    It 'writes the updater and its settings' {
        $dest = Join-Path $TestDrive 'usb-upd'
        $oem = Write-OnOffBoarderPayload -Config (Get-TestConfig -Override @{ updates = @{ includeDrivers = $true; maxRounds = 3 } }) -Destination $dest
        Join-Path $oem 'Install-Updates.ps1' | Should -Exist
        $u = Get-Content (Join-Path $oem 'updates.json') -Raw | ConvertFrom-Json
        $u.windowsUpdate | Should -BeTrue
        $u.includeDrivers | Should -BeTrue
        $u.maxRounds | Should -Be 3
        Join-Path $oem 'updates' | Should -Not -Exist
    }

    It 'copies offline .msu and .cab packages, and nothing else' {
        $src = Join-Path $TestDrive 'patches'
        New-Item -ItemType Directory -Path $src -Force | Out-Null
        foreach ($n in '01-ssu.cab', '02-lcu.msu', 'notes.txt') { Set-Content -Path (Join-Path $src $n) -Value 'x' }
        $cfg = Get-TestConfig
        $cfg.updates.offlinePackagesPath = $src

        (Get-OfflineUpdatePackages -Config $cfg).Name | Should -Be @('01-ssu.cab', '02-lcu.msu')

        $oem = Write-OnOffBoarderPayload -Config $cfg -Destination (Join-Path $TestDrive 'usb-offline')
        Join-Path $oem 'updates/01-ssu.cab' | Should -Exist
        Join-Path $oem 'updates/02-lcu.msu' | Should -Exist
        Join-Path $oem 'updates/notes.txt' | Should -Not -Exist
    }

    It 'leaves disabled apps out of apps.json' {
        $apps = Get-AppsManifestJson -Config (Read-OnOffBoarderConfig -Path $examplePath) | ConvertFrom-Json
        @($apps).Count | Should -Be 4
        $apps.id | Should -Not -Contain 'Google.Chrome'
    }

    It 'writes the receipt script, build.json and the stick marker' {
        $dest = Join-Path $TestDrive 'usb-receipt'
        $build = [ordered]@{ version = '9.8.7'; commit = ''; builtAt = '2026-12-07T19:00:00Z'; config = 'windows.json' }
        $oem = Write-OnOffBoarderPayload -Config (Get-TestConfig) -Destination $dest -BuildInfo $build
        Join-Path $oem 'Write-InstallReceipt.ps1' | Should -Exist
        $marker = Get-Content (Join-Path $dest 'onoffboarder-stick.json') -Raw | ConvertFrom-Json
        $marker.tool | Should -Be 'OnOffBoarder'
        $marker.version | Should -Be '9.8.7'
        $marker.receiptsFolder | Should -Be 'receipts'
        (Get-Content (Join-Path $oem 'build.json') -Raw | ConvertFrom-Json).version | Should -Be '9.8.7'
    }

    It 'writes UTF-8 without a byte order mark' {
        $dest = Join-Path $TestDrive 'nobom'
        Write-OnOffBoarderPayload -Config (Get-TestConfig) -Destination $dest | Out-Null
        $bytes = [IO.File]::ReadAllBytes((Join-Path $dest 'autounattend.xml'))
        $bytes[0] | Should -Be ([byte][char]'<')
    }
}

Describe 'Expand-AnswerTemplate' {
    It 'handles nested blocks, lists and escaping' {
        $t = "{{#each items}}`n{{#if last}}`n<b>{{name}}</b>`n{{/if}}`n{{#unless last}}`n<a>{{name}}{{sep}}</a>`n{{/unless}}`n{{/each}}`nend"
        Expand-AnswerTemplate -Template $t -Values @{ sep = '&'; items = @(@{ name = '<1>'; last = $false }, @{ name = '2'; last = $true }) } |
            Should -Be "<a>&lt;1&gt;&amp;</a>`n<b>2</b>`nend`n"
    }
    It 'refuses unknown values and blocks without an end' {
        { Expand-AnswerTemplate -Template '{{nope}}' -Values @{} } | Should -Throw '*nope*'
        { Expand-AnswerTemplate -Template "{{#if a}}`nx" -Values @{ a = 1 } } | Should -Throw '*no end*'
    }
}

Describe 'Joining an organization' {
    BeforeAll {
        function Get-OrgConfig {
            param([hashtable]$Override = @{})
            $o = @{
                organization = 'Björn & Co'
                account      = @{ password = 'S3cret'; builtInAdministrator = $true; autoLogon = $false }
                updates      = @{ windowsUpdate = $false }
                apps         = @()
                join         = @{ type = 'domain'; domain = 'ad.example.com'; user = 'join'; password = 'p<w' }
                setupScript  = @{ url = 'http://10.0.0.18/setup.ps1'; sha256 = ('ab' * 32); arguments = '-Mode x' }
            }
            foreach ($k in $Override.Keys) { $o[$k] = $Override[$k] }
            Get-TestConfig $o
        }
    }

    It 'joins the domain and uses the built-in administrator' {
        $p = Get-UnattendDoc (Get-OrgConfig)
        (Select-Unattend $p '//u:JoinDomain')[0].InnerText | Should -Be 'ad.example.com'
        (Select-Unattend $p '//u:Identification/u:Credentials/u:Password')[0].InnerText | Should -Be 'p<w'
        (Select-Unattend $p '//u:RegisteredOrganization')[0].InnerText | Should -Be 'Björn & Co'
        (Select-Unattend $p '//u:LocalAccounts').Count | Should -Be 0
        (Select-Unattend $p '//u:AutoLogon').Count | Should -Be 0
        (Select-Unattend $p '//u:FirstLogonCommands').Count | Should -Be 0
        $pw = (Select-Unattend $p '//u:AdministratorPassword/u:Value')[0].InnerText
        [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($pw)) | Should -Be 'S3cretAdministratorPassword'
    }

    It 'runs the setup script from a command that Setup accepts' {
        $p = Get-UnattendDoc (Get-OrgConfig)
        $cmd = (Select-Unattend $p '//u:settings[@pass="specialize"]//u:RunSynchronousCommand/u:Path')[0].InnerText
        # Longer than 259 characters and Setup rejects the whole answer file.
        $cmd.Length | Should -BeLessOrEqual 259
        $script = $p.Doc.unattend.Extensions.SetupScript
        $script | Should -BeLike "*-Uri 'http://10.0.0.18/setup.ps1'*"
        $script | Should -BeLike "*$('AB' * 32)*"
        $script | Should -BeLike '*& $f -Mode x*'
        { [scriptblock]::Create($script) } | Should -Not -Throw
    }

    It 'shows the sign-in page for Entra ID' {
        $p = Get-UnattendDoc (Get-OrgConfig @{ join = @{ type = 'entra' } })
        (Select-Unattend $p '//u:HideOnlineAccountScreens').Count | Should -Be 0
        (Select-Unattend $p '//u:JoinDomain').Count | Should -Be 0
    }

    It 'installs by image number without a product key' {
        $p = Get-UnattendDoc (Get-OrgConfig @{ imageIndex = 1; edition = '' })
        (Select-Unattend $p '//u:MetaData/u:Key')[0].InnerText | Should -Be '/IMAGE/INDEX'
        (Select-Unattend $p '//u:ProductKey').Count | Should -Be 0
    }

    It 'refuses combinations that cannot work' {
        { Get-OrgConfig @{ apps = @('Mozilla.Firefox') } } | Should -Throw '*no local account signs in*'
        { Get-OrgConfig @{ join = @{ type = 'domain'; domain = 'ad.example.com' } } } | Should -Throw '*join.password*'
        { Get-OrgConfig @{ setupScript = @{ url = "http://x/'; evil"; sha256 = ('ab' * 32) } } } | Should -Throw '*setupScript.url*'
        { Get-OrgConfig @{ setupScript = @{ url = 'http://x/a.ps1' } } } | Should -Throw '*setupScript.sha256*'
        { Get-TestConfig @{ join = @{ type = 'entra' } } } | Should -Throw '*builtInAdministrator*'
    }
}

Describe 'The app catalog' {
    It 'has unique winget ids with a scope, grouped by category' {
        $c = Get-AppCatalog
        $c.Count | Should -BeGreaterThan 20
        @($c.id | Sort-Object -Unique).Count | Should -Be $c.Count
        foreach ($a in $c) {
            $a.id | Should -Match '^[A-Za-z0-9][A-Za-z0-9._+\-]*$'
            $a.scope | Should -BeIn @('machine', 'user')
            $a.name | Should -Not -BeNullOrEmpty
        }
        # A category that comes back would get two headings in the list.
        $last = ''; $seen = @()
        foreach ($a in $c) { if ($a.category -ne $last) { $seen | Should -Not -Contain $a.category; $seen += $a.category; $last = $a.category } }
    }

    It 'has every app in the example config' {
        $ids = @((Get-AppCatalog).id)
        $raw = Get-Content -LiteralPath $examplePath -Raw | ConvertFrom-Json
        foreach ($a in $raw.apps) { $id = $a; if ($a -isnot [string]) { $id = $a.id }; $ids | Should -Contain $id }
    }

    It 'selects by number, range, id and minus' {
        $c = @(1..5 | ForEach-Object { [pscustomobject]@{ id = "App.$_"; name = "App $_"; category = 'x'; scope = 'machine' } })
        $r = Select-CatalogApps -Catalog $c -Selected @(@{ id = 'App.1'; source = 'winget' }) -Answer '2-4, Foo.Bar -1 -App.3'
        ($r | ForEach-Object { $_.id }) -join ' ' | Should -Be 'App.2 App.4 Foo.Bar'
        { Select-CatalogApps -Catalog $c -Answer '6' } | Should -Throw '*not in the list*'
        { Select-CatalogApps -Catalog $c -Answer 'a;b' } | Should -Throw '*winget id*'
    }
}
