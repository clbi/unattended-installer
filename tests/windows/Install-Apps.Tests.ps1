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
