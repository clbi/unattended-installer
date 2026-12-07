#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    # Dot-sourcing loads the functions without running the updater.
    . (Join-Path $repoRoot 'windows/payload/Install-Updates.ps1')
}

Describe 'Read-UpdateSettings' {
    It 'defaults to Windows Update on, no drivers, 5 rounds when the file is missing' {
        $s = Read-UpdateSettings -Path (Join-Path $TestDrive 'missing.json')
        $s.windowsUpdate | Should -BeTrue
        $s.includeDrivers | Should -BeFalse
        $s.maxRounds | Should -Be 5
    }

    It 'reads the values written by the USB creator' {
        $p = Join-Path $TestDrive 'updates.json'
        Set-Content -Path $p -Value '{"windowsUpdate":false,"includeDrivers":true,"maxRounds":2}'
        $s = Read-UpdateSettings -Path $p
        $s.windowsUpdate | Should -BeFalse
        $s.includeDrivers | Should -BeTrue
        $s.maxRounds | Should -Be 2
    }
}

Describe 'Update state' {
    It 'starts at round 0 and round-trips through the state file' {
        $p = Join-Path $TestDrive 'state.json'
        $s = Read-UpdateState -Path $p
        $s.round | Should -Be 0
        $s.finished | Should -BeFalse
        @($s.offlineDone).Count | Should -Be 0

        $s.round = 2
        $s.offlineDone = @('01-ssu.msu', '02-lcu.msu')
        Write-UpdateState -Path $p -State $s
        $back = Read-UpdateState -Path $p
        $back.round | Should -Be 2
        $back.offlineDone | Should -Be @('01-ssu.msu', '02-lcu.msu')
    }
}

Describe 'Get-PendingOfflinePackages' {
    BeforeAll {
        $dir = Join-Path $TestDrive 'pkgs'
        New-Item -ItemType Directory -Path $dir | Out-Null
        foreach ($n in '02-lcu.msu', '01-ssu.cab', 'readme.txt', '03-net.msu') {
            Set-Content -Path (Join-Path $dir $n) -Value 'x'
        }
    }

    It 'returns .msu and .cab files in name order' {
        (Get-PendingOfflinePackages -Path $dir).Name | Should -Be @('01-ssu.cab', '02-lcu.msu', '03-net.msu')
    }

    It 'skips packages already applied' {
        (Get-PendingOfflinePackages -Path $dir -Done @('01-ssu.cab')).Name | Should -Be @('02-lcu.msu', '03-net.msu')
    }

    It 'returns nothing when the folder does not exist' {
        @(Get-PendingOfflinePackages -Path (Join-Path $TestDrive 'none')).Count | Should -Be 0
    }
}

Describe 'Get-UpdateSearchCriteria' {
    It 'only searches software updates by default' {
        Get-UpdateSearchCriteria -IncludeDrivers $false | Should -Be "IsInstalled=0 and IsHidden=0 and Type='Software'"
    }

    It 'includes drivers when asked' {
        Get-UpdateSearchCriteria -IncludeDrivers $true | Should -Be 'IsInstalled=0 and IsHidden=0'
    }
}

Describe 'Test-DismRebootCode' {
    It 'treats <Code> as ok=<Ok>, reboot=<Reboot>' -TestCases @(
        @{ Code = 0; Ok = $true; Reboot = $false }
        @{ Code = 3010; Ok = $true; Reboot = $true }
        @{ Code = -2146498530; Ok = $true; Reboot = $false }
        @{ Code = 87; Ok = $false; Reboot = $false }
    ) {
        $r = Test-DismRebootCode -Code $Code
        $r.Ok | Should -Be $Ok
        $r.RebootRequired | Should -Be $Reboot
    }
}

Describe 'Get-NextUpdateStep' {
    It 'is done when nothing was installed' {
        Get-NextUpdateStep -Round 1 -MaxRounds 5 -InstalledCount 0 -RebootRequired $false | Should -Be 'done'
    }

    It 'searches again when updates installed without a restart' {
        Get-NextUpdateStep -Round 1 -MaxRounds 5 -InstalledCount 3 -RebootRequired $false | Should -Be 'again'
    }

    It 'restarts when an update needs it' {
        Get-NextUpdateStep -Round 1 -MaxRounds 5 -InstalledCount 3 -RebootRequired $true | Should -Be 'restart'
    }

    It 'gives up at maxRounds instead of restarting forever' {
        Get-NextUpdateStep -Round 5 -MaxRounds 5 -InstalledCount 3 -RebootRequired $true | Should -Be 'give-up'
        Get-NextUpdateStep -Round 5 -MaxRounds 5 -InstalledCount 3 -RebootRequired $false | Should -Be 'give-up'
    }
}
