#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'rhel/OnOffBoarder.Rhel.psm1') -Force
    $examplePath = Join-Path $repoRoot 'config/rhel.example.json'
    $scriptPath = Join-Path $repoRoot 'rhel/New-RhelUsb.ps1'

    function Get-TestConfig {
        param([hashtable]$Override = @{})
        $base = @{
            computerName = 'pc-01'
            locale       = 'sv_SE.UTF-8'
            timeZone     = 'Europe/Stockholm'
            keyboard     = @{ layout = 'se'; variant = '' }
            account      = @{ name = 'localadmin'; fullName = "Claes O'Brien"; password = 'Hello world!' }
            apps         = @('git', '@development', @{ id = 'org.videolan.VLC'; source = 'flatpak' })
        }
        foreach ($k in $Override.Keys) { $base[$k] = $Override[$k] }
        ConvertTo-RhelConfig -InputObject ([pscustomobject]$base)
    }

    function Get-TestKs {
        param([hashtable]$Config, [hashtable]$Extra = @{})
        New-Kickstart -Config $Config -Salt 'saltstring' @Extra
    }

    # Lines of one %section ... %end block.
    function Get-KsSection {
        param([string]$Ks, [string]$Header)
        $lines = $Ks -split "`n"
        $start = [array]::IndexOf($lines, $Header)
        if ($start -lt 0) { return $null }
        $end = $start + 1
        while ($lines[$end] -ne '%end') { $end++ }
        if ($end -eq $start + 1) { return @() }
        return $lines[($start + 1)..($end - 1)]
    }

    # Trimmed copy of EFI/BOOT/grub.cfg from the Rocky Linux 9.5 DVD.
    $script:RockyGrub = @"
set default="1"

function load_video {
  insmod all_video
}

load_video
set gfxpayload=keep
insmod gzio
insmod part_gpt
insmod ext2

set timeout=60
### END /etc/grub.d/00_header ###

search --no-floppy --set=root -l 'Rocky-9-5-x86_64-dvd'

### BEGIN /etc/grub.d/10_linux ###
menuentry 'Install Rocky Linux 9.5' --class fedora --class gnu-linux --class gnu --class os {
	linuxefi /images/pxeboot/vmlinuz inst.stage2=hd:LABEL=Rocky-9-5-x86_64-dvd quiet
	initrdefi /images/pxeboot/initrd.img
}
menuentry 'Test this media & install Rocky Linux 9.5' --class fedora --class gnu-linux --class gnu --class os {
	linuxefi /images/pxeboot/vmlinuz inst.stage2=hd:LABEL=Rocky-9-5-x86_64-dvd rd.live.check quiet
	initrdefi /images/pxeboot/initrd.img
}
submenu 'Troubleshooting -->' {
	menuentry 'Rescue a Rocky Linux system' --class fedora --class gnu-linux --class gnu --class os {
		linuxefi /images/pxeboot/vmlinuz inst.stage2=hd:LABEL=Rocky-9-5-x86_64-dvd inst.rescue quiet
		initrdefi /images/pxeboot/initrd.img
	}
}
"@ -replace "`r`n", "`n"

    # Trimmed copy of boot/grub2/grub.cfg (BIOS) from the Fedora Server 41 DVD, with CRLF.
    $script:FedoraGrub = ("set default=`"1`"`nset timeout=60`nsearch --file --set=root /images/pxeboot/vmlinuz`n" +
        "menuentry 'Install Fedora 41' --class fedora --class gnu-linux --class gnu --class os {`n" +
        "`tlinux /images/pxeboot/vmlinuz inst.stage2=hd:LABEL=Fedora-S-dvd-x86_64-41 quiet`n" +
        "`tinitrd /images/pxeboot/initrd.img`n}`n") -replace "`n", "`r`n"
}

Describe 'Read-RhelConfig' {
    It 'accepts the example config' {
        $cfg = Read-RhelConfig -Path $examplePath
        $cfg.locale | Should -Be 'en_US.UTF-8'
        $cfg.keyboard.layout | Should -Be 'se'
        $cfg.timeZone | Should -Be 'Europe/Stockholm'
        $cfg.account.fullName | Should -Be ('Administrat' + [char]0xF6 + 'r')
        $cfg.updates.level | Should -Be 'all'
        $cfg.updates.automatic | Should -BeTrue
        $cfg.apps.Count | Should -Be 5
        $cfg.apps[4].id | Should -Be 'org.videolan.VLC'
        $cfg.apps[4].source | Should -Be 'flatpak'
    }

    It 'fails clearly for a missing file' {
        { Read-RhelConfig -Path (Join-Path $TestDrive 'nope.json') } | Should -Throw '*not found*'
    }

    It 'fails clearly for broken JSON' {
        $p = Join-Path $TestDrive 'bad.json'
        Set-Content -Path $p -Value '{ "apps": [ }'
        { Read-RhelConfig -Path $p } | Should -Throw '*not valid JSON*'
    }

    It 'fills in defaults for an empty object' {
        $p = Join-Path $TestDrive 'empty.json'
        Set-Content -Path $p -Value '{}'
        $cfg = Read-RhelConfig -Path $p
        $cfg.account.name | Should -Be 'localadmin'
        $cfg.disk.wipe | Should -BeFalse
        $cfg.disk.layout | Should -Be 'lvm'
        $cfg.environment | Should -Be ''
        $cfg.updates.level | Should -Be 'all'
        @($cfg.apps).Count | Should -Be 0
    }

    It 'resolves a relative offlinePackagesPath against the config folder' {
        $dir = Join-Path $TestDrive 'cfgdir'
        New-Item -ItemType Directory -Path (Join-Path $dir 'rpms') -Force | Out-Null
        $p = Join-Path $dir 'rhel.json'
        Set-Content -Path $p -Value '{ "updates": { "offlinePackagesPath": "rpms" } }'
        (Read-RhelConfig -Path $p).updates.offlinePackagesPath | Should -Be (Resolve-Path (Join-Path $dir 'rpms')).Path
    }

    It 'fails clearly when the offline packages folder is missing' {
        $p = Join-Path $TestDrive 'missing.json'
        Set-Content -Path $p -Value '{ "updates": { "offlinePackagesPath": "no-such-folder" } }'
        { Read-RhelConfig -Path $p } | Should -Throw '*offlinePackagesPath folder not found*'
    }
}

Describe 'ConvertTo-RhelConfig validation' {
    It 'rejects <Case>' -TestCases @(
        @{ Case = 'a bad host name'; Override = @{ computerName = '-pc' }; Message = '*computerName*' }
        @{ Case = 'a Windows time zone'; Override = @{ timeZone = 'W. Europe Standard Time' }; Message = '*timeZone*' }
        @{ Case = 'an upper case layout'; Override = @{ keyboard = @{ layout = 'SE' } }; Message = '*keyboard.layout*' }
        @{ Case = 'a variant with two layouts'; Override = @{ keyboard = @{ layout = 'se,us'; variant = 'nodeadkeys' } }; Message = '*single keyboard.layout*' }
        @{ Case = 'an upper case user'; Override = @{ account = @{ name = 'Admin'; password = 'x' } }; Message = '*account.name*' }
        @{ Case = 'a system user'; Override = @{ account = @{ name = 'root'; password = 'x' } }; Message = '*system account*' }
        @{ Case = 'quotes in the full name'; Override = @{ account = @{ name = 'localadmin'; fullName = 'A "B"'; password = 'x' } }; Message = '*fullName*' }
        @{ Case = 'password and hash together'; Override = @{ account = @{ name = 'localadmin'; password = 'x'; passwordHash = '$6$a$b' } }; Message = '*only one of*' }
        @{ Case = 'an unknown disk layout'; Override = @{ disk = @{ layout = 'zfs' } }; Message = '*disk.layout*' }
        @{ Case = 'a string for disk.wipe'; Override = @{ disk = @{ wipe = 'yes' } }; Message = '*disk.wipe*' }
        @{ Case = 'an unknown update level'; Override = @{ updates = @{ level = 'some' } }; Message = '*updates.level*' }
        @{ Case = 'a string for updates.automatic'; Override = @{ updates = @{ automatic = 'yes' } }; Message = '*updates.automatic*' }
        @{ Case = 'a bad repo URL'; Override = @{ repoUrl = 'dl.rockylinux.org/pub' }; Message = '*repoUrl*' }
        @{ Case = 'a bad environment'; Override = @{ environment = '@^Server' }; Message = '*environment*' }
        @{ Case = 'an environment in apps'; Override = @{ apps = @('@^minimal-environment') }; Message = '*is an environment*' }
        @{ Case = 'a bad package name'; Override = @{ apps = @('git; rm -rf /') }; Message = '*invalid package*' }
        @{ Case = 'a bad Flatpak id'; Override = @{ apps = @(@{ id = 'vlc'; source = 'flatpak' }) }; Message = '*Flatpak app id*' }
        @{ Case = 'an unknown source'; Override = @{ apps = @(@{ id = 'vlc'; source = 'snap' }) }; Message = "*'dnf' or 'flatpak'*" }
        @{ Case = 'a bad ssh key'; Override = @{ ssh = @{ authorizedKeys = @('not a key') } }; Message = '*authorizedKeys*' }
    ) {
        param($Override, $Message)
        { Get-TestConfig -Override $Override } | Should -Throw $Message
    }

    It 'reports every problem at once' {
        $err = { Get-TestConfig -Override @{ computerName = '-'; locale = 'x'; disk = @{ layout = 'x' } } } | Should -Throw -PassThru
        $err.Exception.Message | Should -BeLike '*computerName*'
        $err.Exception.Message | Should -BeLike '*locale*'
        $err.Exception.Message | Should -BeLike '*disk.layout*'
    }

    It 'normalises string and object apps' {
        $cfg = Get-TestConfig
        $cfg.apps[0].id | Should -Be 'git'
        $cfg.apps[0].source | Should -Be 'dnf'
        $cfg.apps[1].id | Should -Be '@development'
        $cfg.apps[2].source | Should -Be 'flatpak'
    }
}

Describe 'New-Kickstart' {
    It 'sets language, keyboard, time zone and host name' {
        $ks = (Get-TestKs (Get-TestConfig)) -split "`n"
        $ks | Should -Contain 'lang sv_SE.UTF-8'
        $ks | Should -Contain "keyboard --xlayouts='se'"
        $ks | Should -Contain 'timezone Europe/Stockholm --utc'
        $ks | Should -Contain 'network --bootproto=dhcp --device=link --activate --hostname=pc-01'
        $ks | Should -Contain 'reboot --eject'
    }

    It 'writes keyboard variants and several layouts' {
        $ks = (Get-TestKs (Get-TestConfig -Override @{ keyboard = @{ layout = 'se'; variant = 'nodeadkeys' } })) -split "`n"
        $ks | Should -Contain "keyboard --xlayouts='se (nodeadkeys)'"
        $ks = (Get-TestKs (Get-TestConfig -Override @{ keyboard = @{ layout = 'se,us' } })) -split "`n"
        $ks | Should -Contain "keyboard --xlayouts='se','us'"
    }

    It 'creates the admin user in wheel with a hashed password and locks root' {
        $ks = (Get-TestKs (Get-TestConfig)) -split "`n"
        $ks | Should -Contain 'rootpw --lock'
        $user = $ks | Where-Object { $_ -like 'user *' }
        $user | Should -BeLike "user --name=localadmin --gecos=`"Claes O'Brien`" --groups=wheel --iscrypted --password=`$6`$saltstring`$*"
        $user | Should -Not -BeLike '*Hello world*'
    }

    It 'uses a ready-made password hash as is' {
        $hash = '$6$abc$' + ('x' * 86)
        $cfg = Get-TestConfig -Override @{ account = @{ name = 'localadmin'; passwordHash = $hash } }
        (Get-TestKs $cfg) | Should -BeLike "*--password=$hash`n*"
    }

    It 'lets -Password override the config password' {
        $pw = ConvertTo-SecureString 'Other1!' -AsPlainText -Force
        $a = Get-TestKs (Get-TestConfig)
        $b = Get-TestKs (Get-TestConfig) -Extra @{ Password = $pw }
        $a | Should -Not -Be $b
    }

    It 'refuses to build without a password' {
        $cfg = Get-TestConfig -Override @{ account = @{ name = 'localadmin' } }
        { New-Kickstart -Config $cfg } | Should -Throw '*No password*'
    }

    It 'lists dnf packages and groups, and adds flatpak for Flatpak apps' {
        $pkgs = Get-KsSection (Get-TestKs (Get-TestConfig)) '%packages'
        $pkgs | Should -Be @('git', '@development', 'flatpak')
    }

    It 'puts the environment first in %packages' {
        $pkgs = Get-KsSection (Get-TestKs (Get-TestConfig -Override @{ environment = 'server-product-environment'; apps = @() })) '%packages'
        $pkgs | Should -Be @('@^server-product-environment')
    }

    It 'installs Flatpak apps from Flathub in %post' {
        $post = Get-KsSection (Get-TestKs (Get-TestConfig)) '%post --log=/root/onoffboarder-post.log'
        $post | Should -Contain 'flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo'
        $post | Should -Contain 'flatpak install -y --noninteractive flathub org.videolan.VLC'
    }

    It 'leaves storage to the user when disk.wipe is false' {
        $ks = (Get-TestKs (Get-TestConfig)) -split "`n"
        $ks | Should -Contain 'graphical'
        $ks | Should -Not -Contain 'zerombr'
        ($ks | Where-Object { $_ -like 'clearpart*' -or $_ -like 'autopart*' }) | Should -BeNullOrEmpty
    }

    It 'erases the disk with the chosen layout when disk.wipe is true' {
        $ks = (Get-TestKs (Get-TestConfig -Override @{ disk = @{ wipe = $true; layout = 'btrfs' } })) -split "`n"
        $ks | Should -Contain 'text'
        $ks | Should -Contain 'zerombr'
        $ks | Should -Contain 'clearpart --all --initlabel'
        $ks | Should -Contain 'autopart --type=btrfs'
    }

    It 'sets up ssh with keys and no password login' {
        $key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGk claes@laptop'
        $ks = Get-TestKs (Get-TestConfig -Override @{ ssh = @{ installServer = $true; authorizedKeys = @($key) } })
        $lines = $ks -split "`n"
        $lines | Should -Contain "sshkey --username=localadmin `"$key`""
        $lines | Should -Contain 'services --enabled=sshd'
        $lines | Should -Contain 'firewall --enabled --service=ssh'
        Get-KsSection $ks '%packages' | Should -Contain 'openssh-server'
        Get-KsSection $ks '%post --log=/root/onoffboarder-post.log' | Should -Contain 'echo "PasswordAuthentication no" > /etc/ssh/sshd_config.d/50-onoffboarder.conf'
    }

    It 'keeps ssh closed by default' {
        $lines = (Get-TestKs (Get-TestConfig)) -split "`n"
        $lines | Should -Contain 'firewall --enabled'
        ($lines | Where-Object { $_ -like '*sshd*' }) | Should -BeNullOrEmpty
    }

    It 'adds a url line only when repoUrl is set' {
        (Get-TestKs (Get-TestConfig)) | Should -Not -BeLike '*url --url*'
        $url = 'https://dl.rockylinux.org/pub/rocky/9/BaseOS/x86_64/os/'
        (Get-TestKs (Get-TestConfig -Override @{ repoUrl = $url })) -split "`n" | Should -Contain "url --url=`"$url`""
    }

    It 'upgrades according to updates.level' -TestCases @(
        @{ Level = 'all'; Expected = 'dnf -y upgrade --refresh' }
        @{ Level = 'security'; Expected = 'dnf -y upgrade --refresh --security' }
    ) {
        param($Level, $Expected)
        $post = Get-KsSection (Get-TestKs (Get-TestConfig -Override @{ updates = @{ level = $Level } })) '%post --log=/root/onoffboarder-post.log'
        $post | Should -Contain $Expected
        $post | Should -Contain 'if dnf -y install dnf-automatic; then'
    }

    It 'does not upgrade or enable dnf-automatic with level none' {
        $ks = Get-TestKs (Get-TestConfig -Override @{ updates = @{ level = 'none' } })
        $ks | Should -Not -BeLike '*upgrade*'
        $ks | Should -Not -BeLike '*dnf-automatic*'
    }

    It 'skips dnf-automatic when updates.automatic is false' {
        $ks = Get-TestKs (Get-TestConfig -Override @{ updates = @{ level = 'all'; automatic = $false } })
        $ks | Should -BeLike '*dnf -y upgrade --refresh*'
        $ks | Should -Not -BeLike '*dnf-automatic*'
    }

    It 'has no nochroot section without offline packages' {
        (Get-TestKs (Get-TestConfig)) | Should -Not -BeLike '*--nochroot*'
    }

    It 'copies and installs offline .rpm packages from the stick, found by label' {
        $dir = Join-Path $TestDrive 'rpms-ks'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $cfg = Get-TestConfig -Override @{ updates = @{ offlinePackagesPath = $dir } }
        $ks = New-Kickstart -Config $cfg -Salt 'saltstring' -Label 'MYSTICK'
        $copy = Get-KsSection $ks '%post --nochroot --log=/mnt/sysimage/root/onoffboarder-copy.log'
        $copy | Should -Contain 'if mount -o ro /dev/disk/by-label/MYSTICK /mnt/onoffboarder-usb; then'
        $post = Get-KsSection $ks '%post --log=/root/onoffboarder-post.log'
        $post | Should -Contain '  dnf -y install /var/cache/onoffboarder/rpms/*.rpm'
        # The copy has to run before the install.
        $ks.IndexOf('--nochroot') | Should -BeLessThan $ks.IndexOf('%post --log=/root')
    }
}

Describe 'Update-RhelGrubConfig' {
    It 'points the Rocky UEFI menu at the stick and the Kickstart' {
        $out = Update-RhelGrubConfig -Content $script:RockyGrub -Label 'ONOFFRHEL'
        $out | Should -Match '(?m)^set default="0"$'
        $out | Should -Match '(?m)^set timeout=5$'
        $out | Should -Match "(?m)^search --no-floppy --set=root -l 'ONOFFRHEL'$"
        $out | Should -Not -Match 'Rocky-9-5-x86_64-dvd'
        $out | Should -Match '(?m)^\tlinuxefi /images/pxeboot/vmlinuz inst\.stage2=hd:LABEL=ONOFFRHEL inst\.ks=hd:LABEL=ONOFFRHEL:/ks\.cfg quiet$'
        $out | Should -Not -Match 'rd\.live\.check'
    }

    It 'leaves the rescue entry without a Kickstart' {
        $out = Update-RhelGrubConfig -Content $script:RockyGrub -Label 'ONOFFRHEL'
        $out | Should -Match '(?m)inst\.stage2=hd:LABEL=ONOFFRHEL inst\.rescue quiet$'
        ([regex]::Matches($out, 'inst\.ks=')).Count | Should -Be 2
    }

    It 'handles the Fedora grub2 menu with CRLF line endings' {
        $out = Update-RhelGrubConfig -Content $script:FedoraGrub -Label 'STICK'
        $out | Should -Match "(?m)^\tlinux /images/pxeboot/vmlinuz inst\.stage2=hd:LABEL=STICK inst\.ks=hd:LABEL=STICK:/ks\.cfg quiet\r$"
        $out | Should -Match '(?m)^set default="0"\r$'
    }

    It 'adds inst.stage2 when the entry has none' {
        $cfg = "menuentry 'x' {`n`tlinux /images/pxeboot/vmlinuz quiet`n}`n"
        $out = Update-RhelGrubConfig -Content $cfg -Label 'L'
        $out | Should -Match '(?m)^\tlinux /images/pxeboot/vmlinuz inst\.stage2=hd:LABEL=L inst\.ks=hd:LABEL=L:/ks\.cfg quiet$'
        $out | Should -Match '(?m)^set default="0"$'
    }

    It 'is idempotent' {
        $once = Update-RhelGrubConfig -Content $script:RockyGrub -Label 'ONOFFRHEL'
        Update-RhelGrubConfig -Content $once -Label 'ONOFFRHEL' | Should -Be $once
    }

    It 'fails on a grub.cfg without an installer kernel' {
        { Update-RhelGrubConfig -Content "menuentry 'x' {`n linux /casper/vmlinuz`n}" -Label 'L' } | Should -Throw '*vmlinuz*'
    }
}

Describe 'New-RhelSyslinuxConfig' {
    It 'boots the installer kernel with the Kickstart by default' {
        $lines = (New-RhelSyslinuxConfig -Label 'ONOFFRHEL') -split "`n"
        $lines | Should -Contain 'DEFAULT install'
        $lines | Should -Contain 'TIMEOUT 50'
        $lines | Should -Contain '  KERNEL /images/pxeboot/vmlinuz'
        $lines | Should -Contain '  APPEND initrd=/images/pxeboot/initrd.img inst.stage2=hd:LABEL=ONOFFRHEL inst.ks=hd:LABEL=ONOFFRHEL:/ks.cfg quiet'
    }
}

Describe 'Write-RhelPayload' {
    It 'writes ks.cfg and syslinux.cfg without a byte order mark' {
        $dest = Join-Path $TestDrive 'stick1'
        New-Item -ItemType Directory -Path $dest | Out-Null
        $ks = Write-RhelPayload -Config (Get-TestConfig) -Destination $dest -Salt 'saltstring'
        $ks | Should -Be (Join-Path $dest 'ks.cfg')
        $bytes = [System.IO.File]::ReadAllBytes($ks)
        $bytes[0] | Should -Be ([byte][char]'#')
        Test-Path (Join-Path $dest 'syslinux/syslinux.cfg') | Should -BeTrue
    }

    It 'patches both grub.cfg files on the stick' {
        $dest = Join-Path $TestDrive 'stick2'
        New-Item -ItemType Directory -Path (Join-Path $dest 'EFI/BOOT'), (Join-Path $dest 'boot/grub2') -Force | Out-Null
        $efi = Join-Path $dest 'EFI/BOOT/grub.cfg'
        $bios = Join-Path $dest 'boot/grub2/grub.cfg'
        [System.IO.File]::WriteAllText($efi, $script:RockyGrub)
        [System.IO.File]::WriteAllText($bios, $script:FedoraGrub)
        (Get-Item $efi).IsReadOnly = $true
        Write-RhelPayload -Config (Get-TestConfig) -Destination $dest -Label 'MYSTICK' | Out-Null
        [System.IO.File]::ReadAllText($efi) | Should -Match 'inst\.ks=hd:LABEL=MYSTICK:/ks\.cfg'
        [System.IO.File]::ReadAllText($bios) | Should -Match 'inst\.ks=hd:LABEL=MYSTICK:/ks\.cfg'
    }

    It 'copies only .rpm files to onoffboarder/rpms on the stick' {
        $src = Join-Path $TestDrive 'rpms-src'
        New-Item -ItemType Directory -Path $src -Force | Out-Null
        Set-Content -Path (Join-Path $src 'b.rpm') -Value 'x'
        Set-Content -Path (Join-Path $src 'a.rpm') -Value 'x'
        Set-Content -Path (Join-Path $src 'readme.txt') -Value 'x'
        $cfg = Get-TestConfig -Override @{ updates = @{ offlinePackagesPath = $src } }
        (@(Get-OfflineRpmPackages -Config $cfg)).Name | Should -Be @('a.rpm', 'b.rpm')
        $dest = Join-Path $TestDrive 'stick3'
        New-Item -ItemType Directory -Path $dest | Out-Null
        Write-RhelPayload -Config $cfg -Destination $dest | Out-Null
        (Get-ChildItem (Join-Path $dest 'onoffboarder/rpms')).Name | Should -Be @('a.rpm', 'b.rpm')
    }
}

Describe 'New-RhelUsb.ps1 folder mode' {
    It 'writes ks.cfg and syslinux.cfg as a dry run' {
        $cfgPath = Join-Path $TestDrive 'rhel.json'
        Set-Content -Path $cfgPath -Value '{ "account": { "name": "localadmin", "password": "Test123!" }, "apps": ["git"] }'
        $out = Join-Path $TestDrive 'out'
        & $scriptPath -ConfigPath $cfgPath -OutputPath $out 6>$null
        @(Get-ChildItem -LiteralPath $out -Recurse -File | ForEach-Object Name | Sort-Object) | Should -Be @('ks.cfg', 'syslinux.cfg')
        Get-Content (Join-Path $out 'ks.cfg') | Should -Contain 'git'
    }
}
