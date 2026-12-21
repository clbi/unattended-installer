#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    # Dot-sourcing loads the functions without running the installer.
    . (Join-Path $repoRoot 'windows/payload/Install-Apps.ps1')
}

Describe 'Get-WingetInstallArguments' {
    It 'builds a silent, exact install' {
        $a = Get-WingetInstallArguments -Id 'Mozilla.Firefox'
        $a[0] | Should -Be 'install'
        $a | Should -Contain '--exact'
        $a | Should -Contain '--silent'
        $a | Should -Contain '--accept-package-agreements'
        $a | Should -Contain '--accept-source-agreements'
        $a[$a.IndexOf('--id') + 1] | Should -Be 'Mozilla.Firefox'
        $a[$a.IndexOf('--source') + 1] | Should -Be 'winget'
    }

    It 'passes the msstore source through' {
        $a = Get-WingetInstallArguments -Id '9NBLGGH4NNS1' -Source 'msstore'
        $a[$a.IndexOf('--source') + 1] | Should -Be 'msstore'
    }

    It 'rejects ids that could inject arguments' {
        { Get-WingetInstallArguments -Id '--force' } | Should -Throw
        { Get-WingetInstallArguments -Id 'a b' } | Should -Throw
    }

    It 'rejects unknown sources' {
        { Get-WingetInstallArguments -Id 'Foo.Bar' -Source 'choco' } | Should -Throw
    }
}

Describe 'Read-AppsManifest' {
    It 'returns nothing when the file is missing' {
        @(Read-AppsManifest -Path (Join-Path $TestDrive 'missing.json')).Count | Should -Be 0
    }

    It 'reads objects and plain strings' {
        $p = Join-Path $TestDrive 'apps.json'
        Set-Content -Path $p -Value '[{"id":"Mozilla.Firefox","source":"winget"},"7zip.7zip",{"id":"Foo.Bar"}]'
        $apps = Read-AppsManifest -Path $p
        $apps.Count | Should -Be 3
        $apps[1].id | Should -Be '7zip.7zip'
        $apps[2].source | Should -Be 'winget'
    }

    It 'reads a single-app manifest' {
        $p = Join-Path $TestDrive 'one.json'
        Set-Content -Path $p -Value '[{"id":"Mozilla.Firefox","source":"winget"}]'
        @(Read-AppsManifest -Path $p).Count | Should -Be 1
    }
}

Describe 'Machine-wide installs' {
    It 'asks winget for the installer for all users and leaves installed apps alone' {
        $a = Get-WingetInstallArguments -Id 'Mozilla.Firefox' -MachineWide -NoUpgrade
        $a[$a.IndexOf('--scope') + 1] | Should -Be 'machine'
        $a | Should -Contain '--no-upgrade'
        Get-WingetInstallArguments -Id 'Mozilla.Firefox' | Should -Not -Contain '--scope'
    }

    It 'finds the newest package folder by version, not by name' {
        foreach ($v in '1.9.0.0_x64', '1.27.350.0_x64', '1.30.0.0_arm64') {
            New-Item -ItemType Directory -Path (Join-Path $TestDrive "Microsoft.DesktopAppInstaller_${v}__8wekyb3d8bbwe") | Out-Null
        }
        Split-Path -Leaf (Get-NewestPackageFolder -Root $TestDrive -Name 'Microsoft.DesktopAppInstaller' -Architecture 'x64') |
            Should -Be 'Microsoft.DesktopAppInstaller_1.27.350.0_x64__8wekyb3d8bbwe'
        Get-NewestPackageFolder -Root $TestDrive -Name 'Missing' -Architecture 'x64' | Should -BeNullOrEmpty
    }

    It 'explains failures' {
        Get-ExitCodeText -Code -1978335216 | Should -BeLike '*all users*'
        Get-ExitCodeText -Code -1978335231 | Should -Be 'winget exit code 0x8A150001'
    }

    It 'writes the results with a message per app' {
        $p = Join-Path $TestDrive 'result.json'
        Write-AppsResult -Path $p -Results @([pscustomobject]@{ Id = 'A.B'; ExitCode = 1; Ok = $false; Message = 'no' })
        $r = @(Get-Content -LiteralPath $p -Raw | ConvertFrom-Json)
        $r[0].Id | Should -Be 'A.B'
        $r[0].Ok | Should -BeFalse
        $r[0].Message | Should -Be 'no'
    }
}
