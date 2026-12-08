#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Import-Module (Join-Path $repoRoot 'common/OnOffBoarder.Common.psm1') -Force

    function Get-Schema([string]$Os) { Read-JsonFile -Path (Join-Path $repoRoot "schemas/$Os.schema.json") }
    function Test-Json5([string]$Json, [string]$Os) {
        Test-OnOffBoarderSchema -InputObject ($Json | ConvertFrom-Json) -Schema (Get-Schema $Os)
    }
}

Describe 'Version' {
    It 'reads a semantic version from VERSION' {
        Get-OnOffBoarderVersion | Should -Match '^\d+\.\d+\.\d+$'
    }

    It 'has a CHANGELOG section for the current version' {
        $v = Get-OnOffBoarderVersion
        (Get-Content (Join-Path $repoRoot 'CHANGELOG.md') -Raw).Contains("## [$v]") | Should -BeTrue
    }

    It 'describes a build in one line' {
        $b = Get-OnOffBoarderBuildInfo -Os windows -ConfigPath 'cfg/windows.json' -Version '1.2.3' -Commit 'abc1234' -Time ([datetime]::new(2026, 12, 7, 19, 0, 0, [DateTimeKind]::Utc))
        $b.version | Should -Be '1.2.3'
        $b.config | Should -Be 'windows.json'
        Format-OnOffBoarderBuildInfo $b | Should -Be 'OnOffBoarder 1.2.3 (abc1234), built 2026-12-07T19:00:00Z from windows.json'
    }
}

Describe 'Test-OnOffBoarderSchema' {
    It 'accepts the example config for <_>' -TestCases @('windows', 'ubuntu', 'rhel') {
        $raw = Read-JsonFile -Path (Join-Path $repoRoot "config/$_.example.json")
        Test-OnOffBoarderSchema -InputObject $raw -Schema (Get-Schema $_) | Should -BeNullOrEmpty
    }

    It 'points out a misspelled key and suggests the right one' {
        $errors = @(Test-Json5 '{ "account": { "pasword": "x" } }' windows)
        $errors.Count | Should -Be 1
        $errors[0] | Should -BeLike "account.pasword: unknown key*Did you mean 'password'?*"
    }

    It 'reports wrong types, enums, ranges and formats with the path' {
        $errors = @(Test-Json5 '{ "disk": { "wipe": "yes" }, "architecture": "x86", "updates": { "maxRounds": 50 }, "computerName": "MY_PC" }' windows)
        $errors | Should -Contain "disk.wipe: must be boolean, not string 'yes'."
        @($errors | Where-Object { $_ -like "architecture: 'x86' is not allowed*" }).Count | Should -Be 1
        $errors | Should -Contain 'updates.maxRounds: must be 20 or less, not 50.'
        @($errors | Where-Object { $_ -like "computerName: 'MY_PC' has the wrong format.*" }).Count | Should -Be 1
    }

    It 'checks app entries that are strings or objects' {
        @(Test-Json5 '{ "apps": [ "Mozilla.Firefox", { "id": "7zip.7zip", "enabled": false } ] }' windows).Count | Should -Be 0
        $errors = @(Test-Json5 '{ "apps": [ { "id": "7zip.7zip", "enable": false }, 42 ] }' windows)
        @($errors | Where-Object { $_ -like "apps``[0``].enable: unknown key*Did you mean 'enabled'?*" }).Count | Should -Be 1
        @($errors | Where-Object { $_ -like 'apps`[1`]: must be string or object, not integer.' }).Count | Should -Be 1
    }

    It 'accepts Ubuntu updates as a string or an object' {
        @(Test-Json5 '{ "updates": "security" }' ubuntu).Count | Should -Be 0
        @(Test-Json5 '{ "updates": { "level": "all", "offlinePackagesPath": "debs" } }' ubuntu).Count | Should -Be 0
        @(Test-Json5 '{ "updates": "sometimes" }' ubuntu)[0] | Should -BeLike "updates: 'sometimes' is not allowed*"
    }

    It 'requires the id of an app object' {
        @(Test-Json5 '{ "apps": [ { "source": "snap" } ] }' ubuntu) | Should -Contain 'apps[0].id: is required.'
    }
}

Describe 'Get-EditDistance' {
    It 'counts edits' {
        Get-EditDistance 'pasword' 'password' | Should -Be 1
        Get-EditDistance 'timezone' 'timeZone' | Should -Be 0
        Get-EditDistance '' 'abc' | Should -Be 3
    }
}

Describe 'Test-WingetPackageId' {
    It 'rejects ids with spaces or shell characters without asking anyone' {
        Test-WingetPackageId -Id 'a b' | Should -Be 'not-found'
    }

    It 'falls back to the winget-pkgs repository when winget is not installed' {
        Mock -ModuleName OnOffBoarder.Common Get-Command { $null } -ParameterFilter { $Name -eq 'winget' }
        Mock -ModuleName OnOffBoarder.Common Invoke-HttpStatus { 200 } -ParameterFilter { $Uri -eq 'https://github.com/microsoft/winget-pkgs/tree/master/manifests/m/Mozilla/Firefox' }
        Mock -ModuleName OnOffBoarder.Common Invoke-HttpStatus { 404 } -ParameterFilter { $Uri -like '*Nope*' }
        Mock -ModuleName OnOffBoarder.Common Invoke-HttpStatus { 0 } -ParameterFilter { $Uri -like '*Python*' }
        Test-WingetPackageId -Id 'Mozilla.Firefox' | Should -Be 'found'
        Test-WingetPackageId -Id 'Nope.Nothing' | Should -Be 'not-found'
        Test-WingetPackageId -Id 'Python.Python.3.13' | Should -Be 'unknown'
        Test-WingetPackageId -Id '9NBLGGH4NNS1' -Source msstore | Should -Be 'unknown'
    }
}

Describe 'Read-PasswordFile' {
    It 'reads a DPAPI password file on Windows' -Skip:([System.Environment]::OSVersion.Platform -ne 'Win32NT') {
        $path = Join-Path $TestDrive 'admin.secret'
        ConvertTo-SecureString 'P@ss w0rd!' -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath $path
        $s = Read-PasswordFile -Path $path
        ([System.Net.NetworkCredential]::new('', $s)).Password | Should -Be 'P@ss w0rd!'
    }

    It 'explains that it needs Windows elsewhere' -Skip:([System.Environment]::OSVersion.Platform -eq 'Win32NT') {
        { Read-PasswordFile -Path 'x.secret' } | Should -Throw '*needs Windows*'
    }

    It 'explains what to do when the file cannot be decrypted' -Skip:([System.Environment]::OSVersion.Platform -ne 'Win32NT') {
        $path = Join-Path $TestDrive 'broken.secret'
        Set-Content -LiteralPath $path -Value 'not encrypted'
        { Read-PasswordFile -Path $path } | Should -Throw '*Could not decrypt*'
    }
}

Describe 'Initialize-UsbDisk' {
    BeforeAll {
        # The Storage cmdlets exist only on Windows. Stubs let Pester mock them on Linux too.
        foreach ($name in 'Get-Disk', 'Clear-Disk', 'Initialize-Disk', 'Set-Disk') {
            if (-not (Get-Command $name -ErrorAction SilentlyContinue)) {
                Set-Item -Path "function:global:$name" -Value { param([int]$Number, [string]$PartitionStyle, [switch]$RemoveData, [switch]$RemoveOEM, [switch]$Confirm) }
            }
        }
    }

    BeforeEach {
        # Each test sets the states Get-Disk returns, in order.
        $script:diskStates = [System.Collections.Generic.Queue[string]]::new()
        Mock -ModuleName OnOffBoarder.Common Get-Disk { [pscustomobject]@{ PartitionStyle = $script:diskStates.Dequeue() } }
        Mock -ModuleName OnOffBoarder.Common Clear-Disk { }
        Mock -ModuleName OnOffBoarder.Common Initialize-Disk { }
        Mock -ModuleName OnOffBoarder.Common Set-Disk { }
    }

    It 'initializes a RAW disk without clearing it' {
        'RAW', 'GPT' | ForEach-Object { $script:diskStates.Enqueue($_) }
        Initialize-UsbDisk -DiskNumber 3 -PartitionStyle GPT
        Should -Invoke -ModuleName OnOffBoarder.Common Clear-Disk -Times 0 -Exactly
        Should -Invoke -ModuleName OnOffBoarder.Common Initialize-Disk -Times 1 -Exactly -ParameterFilter { $PartitionStyle -eq 'GPT' }
    }

    It 'converts a disk that Clear-Disk left as MBR to GPT' {
        'MBR', 'MBR', 'GPT' | ForEach-Object { $script:diskStates.Enqueue($_) }
        Initialize-UsbDisk -DiskNumber 3 -PartitionStyle GPT
        Should -Invoke -ModuleName OnOffBoarder.Common Clear-Disk -Times 1 -Exactly
        Should -Invoke -ModuleName OnOffBoarder.Common Initialize-Disk -Times 0 -Exactly
        Should -Invoke -ModuleName OnOffBoarder.Common Set-Disk -Times 1 -Exactly -ParameterFilter { $PartitionStyle -eq 'GPT' }
    }

    It 'leaves a cleared disk that already has the right style alone' {
        'MBR', 'MBR', 'MBR' | ForEach-Object { $script:diskStates.Enqueue($_) }
        Initialize-UsbDisk -DiskNumber 3 -PartitionStyle MBR
        Should -Invoke -ModuleName OnOffBoarder.Common Initialize-Disk -Times 0 -Exactly
        Should -Invoke -ModuleName OnOffBoarder.Common Set-Disk -Times 0 -Exactly
    }

    It 'initializes a disk that Clear-Disk left RAW' {
        'GPT', 'RAW', 'MBR' | ForEach-Object { $script:diskStates.Enqueue($_) }
        Initialize-UsbDisk -DiskNumber 3 -PartitionStyle MBR
        Should -Invoke -ModuleName OnOffBoarder.Common Initialize-Disk -Times 1 -Exactly -ParameterFilter { $PartitionStyle -eq 'MBR' }
    }

    It 'fails when the disk does not end up with the right style' {
        'GPT', 'GPT', 'GPT' | ForEach-Object { $script:diskStates.Enqueue($_) }
        { Initialize-UsbDisk -DiskNumber 3 -PartitionStyle MBR } | Should -Throw '*expected MBR*'
    }
}
