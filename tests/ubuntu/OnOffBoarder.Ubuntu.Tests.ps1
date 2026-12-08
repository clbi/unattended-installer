#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'ubuntu/OnOffBoarder.Ubuntu.psm1') -Force
    Import-Module powershell-yaml
    $examplePath = Join-Path $repoRoot 'config/ubuntu.example.json'
    $scriptPath = Join-Path $repoRoot 'ubuntu/New-UbuntuUsb.ps1'

    function Get-TestConfig {
        param([hashtable]$Override = @{})
        $base = @{
            computerName = 'pc-01'
            locale       = 'sv_SE.UTF-8'
            timeZone     = 'Europe/Stockholm'
            keyboard     = @{ layout = 'se'; variant = '' }
            account      = @{ name = 'localadmin'; fullName = "Claes O'Brien"; password = 'Hello world!' }
            apps         = @('git', @{ id = 'code'; source = 'snap'; classic = $true }, @{ id = 'vlc'; source = 'snap' })
        }
        foreach ($k in $Override.Keys) { $base[$k] = $Override[$k] }
        ConvertTo-UbuntuConfig -InputObject ([pscustomobject]$base)
    }

    function Get-TestYaml {
        param([hashtable]$Config, [hashtable]$Extra = @{})
        ConvertFrom-Yaml (New-AutoinstallYaml -Config $Config -Salt 'saltstring' @Extra)
    }

    # Trimmed copies of boot/grub/grub.cfg from the Ubuntu 24.04 ISOs.
    $script:ServerGrub = "set timeout=30`n`nloadfont unicode`n`nmenuentry `"Try or Install Ubuntu Server`" {`n`tset gfxpayload=keep`n`tlinux`t/casper/vmlinuz  ---`n`tinitrd`t/casper/initrd`n}`nmenuentry `"Ubuntu Server with the HWE kernel`" {`n`tset gfxpayload=keep`n`tlinux`t/casper/hwe-vmlinuz  ---`n`tinitrd`t/casper/hwe-initrd`n}`n"
    $script:DesktopGrub = "set timeout=30`r`nmenuentry `"Try or Install Ubuntu`" {`r`n`tset gfxpayload=keep`r`n`tlinux`t/casper/vmlinuz  --- quiet splash`r`n`tinitrd`t/casper/initrd`r`n}`r`n"
}

Describe 'Read-UbuntuConfig' {
    It 'accepts the example config' {
        $cfg = Read-UbuntuConfig -Path $examplePath
        $cfg.locale | Should -Be 'en_US.UTF-8'
        $cfg.keyboard.layout | Should -Be 'se'
        $cfg.timeZone | Should -Be 'Europe/Stockholm'
        $cfg.account.fullName | Should -Be ('Administrat' + [char]0xF6 + 'r')
        $cfg.apps.Count | Should -Be 5
        $cfg.apps[3].id | Should -Be 'code'
        $cfg.apps[3].source | Should -Be 'snap'
        $cfg.apps[3].classic | Should -BeTrue
    }

    It 'fails clearly for a missing file' {
        { Read-UbuntuConfig -Path (Join-Path $TestDrive 'nope.json') } | Should -Throw '*not found*'
    }

    It 'fails clearly for broken JSON' {
        $p = Join-Path $TestDrive 'bad.json'
        Set-Content -Path $p -Value '{ "apps": [ }'
        { Read-UbuntuConfig -Path $p } | Should -Throw '*not valid JSON*'
    }

    It 'fills in defaults for an empty object' {
        $p = Join-Path $TestDrive 'empty.json'
        Set-Content -Path $p -Value '{}'
        $cfg = Read-UbuntuConfig -Path $p
        $cfg.computerName | Should -Be 'ubuntu'
        $cfg.account.name | Should -Be 'localadmin'
        $cfg.disk.wipe | Should -BeFalse
        $cfg.disk.layout | Should -Be 'lvm'
        $cfg.updates.level | Should -Be 'all'
        $cfg.updates.offlinePackagesPath | Should -Be ''
        @($cfg.apps).Count | Should -Be 0
    }

    It 'still accepts updates as a plain string' {
        $p = Join-Path $TestDrive 'oldstyle.json'
        Set-Content -Path $p -Value '{ "updates": "security" }'
        (Read-UbuntuConfig -Path $p).updates.level | Should -Be 'security'
    }

    It 'resolves a relative offlinePackagesPath against the config folder' {
        $dir = Join-Path $TestDrive 'cfgdir'
        New-Item -ItemType Directory -Path (Join-Path $dir 'debs') -Force | Out-Null
        $p = Join-Path $dir 'ubuntu.json'
        Set-Content -Path $p -Value '{ "updates": { "level": "all", "offlinePackagesPath": "debs" } }'
        (Read-UbuntuConfig -Path $p).updates.offlinePackagesPath | Should -Be (Resolve-Path (Join-Path $dir 'debs')).Path
    }

    It 'fails clearly when the offline packages folder is missing' {
        $p = Join-Path $TestDrive 'nodebs.json'
        Set-Content -Path $p -Value '{ "updates": { "offlinePackagesPath": "nope" } }'
        { Read-UbuntuConfig -Path $p } | Should -Throw '*offlinePackagesPath*not found*'
    }
}

Describe 'ConvertTo-UbuntuConfig validation' {
    It 'rejects <Case>' -TestCases @(
        @{ Case = 'a hostname with a dot'; Override = @{ computerName = 'pc.local' }; Message = '*computerName*' }
        @{ Case = 'the Windows "*" hostname'; Override = @{ computerName = '*' }; Message = '*computerName*' }
        @{ Case = 'a Windows style locale'; Override = @{ locale = 'sv-SE' }; Message = '*locale*' }
        @{ Case = 'a Windows time zone'; Override = @{ timeZone = 'W. Europe Standard Time' }; Message = '*timeZone*IANA*' }
        @{ Case = 'a bad keyboard layout'; Override = @{ keyboard = @{ layout = 'Swedish' } }; Message = '*keyboard.layout*' }
        @{ Case = 'an uppercase user name'; Override = @{ account = @{ name = 'Admin'; password = 'x' } }; Message = '*account.name*' }
        @{ Case = 'the root user'; Override = @{ account = @{ name = 'root'; password = 'x' } }; Message = '*reserved*' }
        @{ Case = 'the admin user'; Override = @{ account = @{ name = 'admin'; password = 'x' } }; Message = '*admin*reserved*' }
        @{ Case = 'the sudo group name'; Override = @{ account = @{ name = 'sudo'; password = 'x' } }; Message = '*reserved*' }
        @{ Case = 'a full name with a colon'; Override = @{ account = @{ name = 'localadmin'; fullName = 'a:b' } }; Message = '*fullName*' }
        @{ Case = 'a malformed password hash'; Override = @{ account = @{ name = 'localadmin'; passwordHash = 'secret' } }; Message = '*passwordHash*' }
        @{ Case = 'both password and hash'; Override = @{ account = @{ name = 'localadmin'; password = 'x'; passwordHash = '$6$abc$def' } }; Message = '*only one of*password, passwordHash*' }
        @{ Case = 'both password file and hash'; Override = @{ account = @{ name = 'localadmin'; passwordFile = 'a.secret'; passwordHash = '$6$abc$def' } }; Message = '*only one of*passwordHash, passwordFile*' }
        @{ Case = 'a non-boolean wipe flag'; Override = @{ disk = @{ wipe = 'yes' } }; Message = '*disk.wipe*' }
        @{ Case = 'an unknown disk layout'; Override = @{ disk = @{ layout = 'raid' } }; Message = '*disk.layout*' }
        @{ Case = 'an unknown updates value'; Override = @{ updates = 'none' }; Message = '*updates*' }
        @{ Case = 'an unknown updates.level'; Override = @{ updates = @{ level = 'none' } }; Message = '*updates.level*' }
        @{ Case = 'a bad ssh key'; Override = @{ ssh = @{ authorizedKeys = @('not a key') } }; Message = '*ssh.authorizedKeys`[0`]*' }
        @{ Case = 'an apt name with shell characters'; Override = @{ apps = @('vim; rm -rf /') }; Message = '*apps`[0`]*apt*' }
        @{ Case = 'a snap name with uppercase'; Override = @{ apps = @(@{ id = 'VLC'; source = 'snap' }) }; Message = '*apps`[0`]*snap*' }
        @{ Case = 'classic on an apt package'; Override = @{ apps = @(@{ id = 'git'; classic = $true }) }; Message = '*only apply to snaps*' }
        @{ Case = 'an unknown app source'; Override = @{ apps = @(@{ id = 'foo'; source = 'flatpak' }) }; Message = '*source*' }
    ) {
        { Get-TestConfig -Override $Override } | Should -Throw $Message
    }

    It 'reports every problem at once' {
        $err = { Get-TestConfig -Override @{ locale = 'x'; computerName = '-bad' } } | Should -Throw -PassThru
        $err.Exception.Message | Should -BeLike '*locale*'
        $err.Exception.Message | Should -BeLike '*computerName*'
    }

    It 'normalises string and object apps' {
        $cfg = Get-TestConfig
        $cfg.apps[0].id | Should -Be 'git'
        $cfg.apps[0].source | Should -Be 'apt'
        $cfg.apps[1].channel | Should -Be 'stable'
        $cfg.apps[1].classic | Should -BeTrue
        $cfg.apps[2].classic | Should -BeFalse
    }

    It 'accepts an OpenSSH public key' {
        $key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGq0b2n8nQx1 claes@laptop'
        $cfg = Get-TestConfig -Override @{ ssh = @{ installServer = $true; authorizedKeys = @($key) } }
        $cfg.ssh.authorizedKeys | Should -Be @($key)
    }
}

Describe 'ConvertTo-Sha512CryptHash' {
    It 'matches the SHA-crypt specification test vector' {
        ConvertTo-Sha512CryptHash -Password 'Hello world!' -Salt 'saltstring' |
            Should -BeExactly '$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1'
    }

    It 'matches openssl passwd -6 for a UTF-8 password and a 16 character salt' {
        $pw = 'P@ss w0rd! ' + [char]0xE5 + [char]0xE4 + [char]0xF6
        ConvertTo-Sha512CryptHash -Password $pw -Salt 'abcdefgh12345678' |
            Should -BeExactly '$6$abcdefgh12345678$lUbp2Qy62Ia6LC4UVqaMs8NfAEiDojYZ1fl2brpD6qzTh3/fH8DWJ60vF4mFzTKN33Inp1QFSZ23Lpk96l33p0'
    }

    It 'uses a random 16 character salt by default' {
        $a = ConvertTo-Sha512CryptHash -Password 'x'
        $b = ConvertTo-Sha512CryptHash -Password 'x'
        $a | Should -Match '^\$6\$[./0-9A-Za-z]{16}\$[./0-9A-Za-z]{86}$'
        $a | Should -Not -Be $b
    }
}

Describe 'New-AutoinstallYaml' {
    It 'produces autoinstall version 1 with locale, keyboard and time zone' {
        $y = Get-TestYaml (Get-TestConfig)
        $y.version | Should -Be 1
        $y.locale | Should -Be 'sv_SE.UTF-8'
        $y.keyboard.layout | Should -Be 'se'
        $y.keyboard.variant | Should -Be ''
        $y.timezone | Should -Be 'Europe/Stockholm'
        $y.shutdown | Should -Be 'reboot'
        $y.updates | Should -Be 'all'
    }

    It 'writes the configured update level' {
        (Get-TestYaml (Get-TestConfig -Override @{ updates = 'security' })).updates | Should -Be 'security'
    }

    It 'has no .deb late-commands without offline packages' {
        $cmds = @((Get-TestYaml (Get-TestConfig))['late-commands'])
        @($cmds | Where-Object { $_ -like '*onoffboarder/debs*' }).Count | Should -Be 0
    }

    It 'installs offline .deb packages from the stick in late-commands, before the receipt' {
        $cfg = Get-TestConfig
        $cfg.updates.offlinePackagesPath = $TestDrive
        $cmds = @((Get-TestYaml $cfg)['late-commands'])
        $cmds[0] | Should -BeLike '*cp /cdrom/onoffboarder/debs/`*.deb /target/var/cache/onoffboarder/debs/*'
        $cmds[1] | Should -BeLike "*curtin in-target*apt-get install -y /var/cache/onoffboarder/debs/``*.deb'*"
        $cmds[2] | Should -Be 'rm -rf /target/var/cache/onoffboarder/debs'
        $cmds[-2] | Should -BeLike '*onoffboarder-receipt write*'
    }

    It 'writes the install receipt and saves it to the stick in late-commands' {
        $cmds = @((Get-TestYaml (Get-TestConfig))['late-commands'])
        $install = @($cmds | Where-Object { $_ -like 'echo * | base64 -d > /target/usr/local/sbin/onoffboarder-receipt*' })
        $install.Count | Should -Be 1
        $b64 = ($install[0] -split ' ')[1]
        $script = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
        $script | Should -BeLike '#!/bin/sh*'
        $script | Should -Not -BeLike "*`r*"
        $cmds | Should -Contain 'curtin in-target --target=/target -- /usr/local/sbin/onoffboarder-receipt write "git" "code vlc" || true'
        $cmds[-1] | Should -Be 'sh /target/usr/local/sbin/onoffboarder-receipt save /target/var/log/onoffboarder/receipt.txt || true'
    }

    It 'puts the build line into the new system when given build info' {
        $build = [ordered]@{ version = '9.8.7'; commit = 'abc1234'; builtAt = '2026-12-07T19:00:00Z'; config = 'ubuntu.json' }
        $text = New-AutoinstallYaml -Config (Get-TestConfig) -Salt 'saltstring' -BuildInfo $build
        $text | Should -BeLike '# Generated by OnOffBoarder 9.8.7 (abc1234), built 2026-12-07T19:00:00Z from ubuntu.json.*'
        $cmd = @((ConvertFrom-Yaml $text)['late-commands'] | Where-Object { $_ -like '*/etc/onoffboarder/build.txt' })[0]
        $b64 = ($cmd -split ' ')[1]
        [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64)) | Should -Be "OnOffBoarder 9.8.7 (abc1234), built 2026-12-07T19:00:00Z from ubuntu.json`n"
    }

    It 'saves the installer logs to the stick when the install fails' {
        $cmds = @((Get-TestYaml (Get-TestConfig))['error-commands'])
        $cmds.Count | Should -Be 1
        $cmds[0] | Should -BeLike '*tar -czf /tmp/installer-logs.tar.gz -C /var/log installer*save /tmp/installer-logs.tar.gz*'
    }

    It 'creates the admin user with a hashed password' {
        $y = Get-TestYaml (Get-TestConfig)
        $y.identity.hostname | Should -Be 'pc-01'
        $y.identity.username | Should -Be 'localadmin'
        $y.identity.realname | Should -Be "Claes O'Brien"
        $y.identity.password | Should -BeExactly '$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1'
        (New-AutoinstallYaml -Config (Get-TestConfig)) | Should -Not -BeLike '*Hello world!*'
    }

    It 'uses a ready-made password hash as is' {
        $hash = '$6$abc$xyz'
        $y = Get-TestYaml (Get-TestConfig -Override @{ account = @{ name = 'localadmin'; passwordHash = $hash } })
        $y.identity.password | Should -BeExactly $hash
        $y.identity.realname | Should -Be 'localadmin'
    }

    It 'lets -Password override the config password' {
        $secure = ConvertTo-SecureString 'Hello world!' -AsPlainText -Force
        $cfg = Get-TestConfig -Override @{ account = @{ name = 'localadmin'; password = 'other' } }
        $y = Get-TestYaml $cfg -Extra @{ Password = $secure }
        $y.identity.password | Should -BeLike '$6$saltstring$svn8UoSV*'
    }

    It 'refuses to build without a password' {
        $cfg = Get-TestConfig -Override @{ account = @{ name = 'localadmin' } }
        { New-AutoinstallYaml -Config $cfg } | Should -Throw '*No password*'
    }

    It 'lists apt packages and snaps' {
        $y = Get-TestYaml (Get-TestConfig)
        @($y.packages) | Should -Be @('git')
        $y.snaps.Count | Should -Be 2
        $y.snaps[0].name | Should -Be 'code'
        $y.snaps[0].channel | Should -Be 'stable'
        $y.snaps[0].classic | Should -BeTrue
        $y.snaps[1].classic | Should -BeFalse
    }

    It 'leaves out packages and snaps when there are no apps' {
        $y = Get-TestYaml (Get-TestConfig -Override @{ apps = @() })
        $y.ContainsKey('packages') | Should -BeFalse
        $y.ContainsKey('snaps') | Should -BeFalse
    }

    It 'sets storage layout, ssh and source' {
        $key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGq0b2n8nQx1 claes@laptop'
        $cfg = Get-TestConfig -Override @{
            disk   = @{ layout = 'direct' }
            ssh    = @{ installServer = $true; authorizedKeys = @($key) }
            source = 'ubuntu-desktop'
        }
        $y = Get-TestYaml $cfg
        $y.storage.layout.name | Should -Be 'direct'
        $y.ssh.'install-server' | Should -BeTrue
        $y.ssh.'allow-pw' | Should -BeFalse
        @($y.ssh.'authorized-keys') | Should -Be @($key)
        $y.source.id | Should -Be 'ubuntu-desktop'
    }

    It 'has no source section by default' {
        (Get-TestYaml (Get-TestConfig)).ContainsKey('source') | Should -BeFalse
    }
}

Describe 'Update-UbuntuGrubConfig' {
    It 'shortens the timeout and leaves the kernel line alone without -Autoinstall' {
        $out = Update-UbuntuGrubConfig -Content $script:ServerGrub
        $out | Should -BeLike 'set timeout=5*'
        $out | Should -Not -BeLike '*autoinstall*'
    }

    It 'adds autoinstall to the first server entry only' {
        $out = Update-UbuntuGrubConfig -Content $script:ServerGrub -Autoinstall
        $out | Should -BeLike "*linux`t/casper/vmlinuz  autoinstall ---`n*"
        $out | Should -BeLike "*linux`t/casper/hwe-vmlinuz  ---`n*"
        ([regex]::Matches($out, 'autoinstall')).Count | Should -Be 1
    }

    It 'handles the desktop entry with CRLF line endings' {
        $out = Update-UbuntuGrubConfig -Content $script:DesktopGrub -Autoinstall -Timeout 3
        $out | Should -BeLike "set timeout=3`r`n*"
        $out | Should -BeLike "*/casper/vmlinuz  autoinstall --- quiet splash`r`n*"
    }

    It 'is idempotent' {
        $once = Update-UbuntuGrubConfig -Content $script:ServerGrub -Autoinstall
        Update-UbuntuGrubConfig -Content $once -Autoinstall | Should -BeExactly $once
    }

    It 'fails on a grub.cfg without a casper kernel' {
        { Update-UbuntuGrubConfig -Content "set timeout=10`n" -Autoinstall } | Should -Throw '*casper*'
    }
}

Describe 'Write-UbuntuPayload' {
    It 'writes autoinstall.yaml at the root without a byte order mark' {
        $dest = Join-Path $TestDrive 'usb'
        $path = Write-UbuntuPayload -Config (Get-TestConfig) -Destination $dest
        $path | Should -Be (Join-Path $dest 'autoinstall.yaml')
        $bytes = [IO.File]::ReadAllBytes($path)
        $bytes[0] | Should -Be ([byte][char]'#')
        (ConvertFrom-Yaml ([IO.File]::ReadAllText($path))).identity.username | Should -Be 'localadmin'
    }

    It 'patches grub.cfg on the stick according to disk.wipe' {
        foreach ($wipe in $false, $true) {
            $dest = Join-Path $TestDrive "stick-$wipe"
            $grub = Join-Path $dest 'boot/grub/grub.cfg'
            New-Item -ItemType Directory -Path (Split-Path $grub) -Force | Out-Null
            [IO.File]::WriteAllText($grub, $script:ServerGrub)
            (Get-Item $grub).IsReadOnly = $true

            $cfg = Get-TestConfig -Override @{ disk = @{ wipe = $wipe } }
            Write-UbuntuPayload -Config $cfg -Destination $dest | Out-Null

            $text = [IO.File]::ReadAllText($grub)
            $text | Should -BeLike 'set timeout=5*'
            ($text -like '*autoinstall ---*') | Should -Be $wipe
        }
    }
}

Describe 'Offline .deb packages' {
    It 'copies only .deb files to onoffboarder/debs on the stick' {
        $src = Join-Path $TestDrive 'debs-src'
        New-Item -ItemType Directory -Path $src -Force | Out-Null
        foreach ($n in 'b_1.0_amd64.deb', 'a_2.0_all.deb', 'notes.txt') { Set-Content -Path (Join-Path $src $n) -Value 'x' }
        $cfg = Get-TestConfig
        $cfg.updates.offlinePackagesPath = $src

        (Get-OfflineDebPackages -Config $cfg).Name | Should -Be @('a_2.0_all.deb', 'b_1.0_amd64.deb')

        $dest = Join-Path $TestDrive 'stick-debs'
        Write-UbuntuPayload -Config $cfg -Destination $dest | Out-Null
        @(Get-ChildItem -LiteralPath (Join-Path $dest 'onoffboarder/debs')).Name | Should -Be @('a_2.0_all.deb', 'b_1.0_amd64.deb')
    }

    It 'writes no debs folder without offline packages' {
        $dest = Join-Path $TestDrive 'stick-nodebs'
        Write-UbuntuPayload -Config (Get-TestConfig) -Destination $dest | Out-Null
        Join-Path $dest 'onoffboarder' | Should -Not -Exist
    }
}

Describe 'New-UbuntuUsb.ps1 folder mode' {
    It 'writes only autoinstall.yaml and the stick marker as a dry run' {
        $cfgPath = Join-Path $TestDrive 'ubuntu.json'
        Set-Content -Path $cfgPath -Value '{ "account": { "name": "localadmin", "password": "Test123!" }, "apps": ["git"] }'
        $out = Join-Path $TestDrive 'out'
        & $scriptPath -ConfigPath $cfgPath -OutputPath $out 6>$null
        @(Get-ChildItem -LiteralPath $out -Recurse -File | Sort-Object Name).Name | Should -Be @('autoinstall.yaml', 'onoffboarder-stick.json')
        (ConvertFrom-Yaml (Get-Content (Join-Path $out 'autoinstall.yaml') -Raw)).packages | Should -Be @('git')
    }
}
