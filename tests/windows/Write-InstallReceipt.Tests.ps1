#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    # Dot-sourcing loads the functions without writing a receipt.
    . (Join-Path $repoRoot 'windows/payload/Write-InstallReceipt.ps1')

    $script:Os = [ordered]@{
        name = 'Microsoft Windows 11 Pro'; version = '24H2'; build = '26100.2605'; computerName = 'PC-01'
        manufacturer = 'LENOVO'; model = '21K5'; serialNumber = 'PF123456'; hotfixes = @('KB5048667')
    }

    function New-Folder {
        param([hashtable]$Files)
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        foreach ($k in $Files.Keys) { Set-Content -LiteralPath (Join-Path $dir $k) -Value $Files[$k] }
        return $dir
    }
}

Describe 'Get-InstallReceipt' {
    It 'combines build info, app results and update state' {
        $dir = New-Folder @{
            'build.json'         = '{ "tool": "OnOffBoarder", "version": "1.0.0", "commit": "abc1234", "builtAt": "2026-12-07T19:00:00Z", "config": "windows.json" }'
            'apps.json'          = '[ { "id": "Mozilla.Firefox", "source": "winget" }, { "id": "7zip.7zip", "source": "winget" }, { "id": "VideoLAN.VLC", "source": "winget" } ]'
            'apps-result.json'   = '[ { "Id": "Mozilla.Firefox", "ExitCode": 0, "Ok": true }, { "Id": "7zip.7zip", "ExitCode": 1603, "Ok": false } ]'
            'updates.json'       = '{ "windowsUpdate": true, "includeDrivers": false, "maxRounds": 5 }'
            'updates-state.json' = '{ "round": 2, "offlineDone": [], "finished": true, "installed": ["2026-12 Cumulative Update (KB5048667)"], "result": "up to date" }'
        }
        $r = Get-InstallReceipt -Folder $dir -Os $script:Os -Time ([datetime]'2026-12-08T10:00:00Z')
        $r.computer | Should -Be 'PC-01'
        $r.builtWith | Should -Be 'OnOffBoarder 1.0.0 (abc1234), built 2026-12-07T19:00:00Z from windows.json'
        @($r.apps).Count | Should -Be 3
        $r.apps[0].status | Should -Be 'installed'
        $r.apps[1].status | Should -Be 'FAILED (exit code 1603)'
        $r.apps[2].status | Should -Be 'not run'
        $r.updates.status | Should -Be 'up to date'
        $r.updates.rounds | Should -Be 2
        $r.updates.installed | Should -Be @('2026-12 Cumulative Update (KB5048667)')
    }

    It 'says what has not run yet on a fresh install' {
        $dir = New-Folder @{
            'apps.json'    = '[ { "id": "Mozilla.Firefox", "source": "winget" } ]'
            'updates.json' = '{ "windowsUpdate": true, "includeDrivers": false, "maxRounds": 5 }'
        }
        $r = Get-InstallReceipt -Folder $dir -Os $script:Os
        $r.apps[0].status | Should -Be 'not run yet'
        $r.updates.status | Should -Be 'not run yet'
        $r.builtWith | Should -Be ''
    }

    It 'shows updates in progress between restarts, and off when disabled' {
        $dir = New-Folder @{
            'updates.json'       = '{ "windowsUpdate": true }'
            'updates-state.json' = '{ "round": 1, "offlineDone": [], "finished": false }'
        }
        (Get-InstallReceipt -Folder $dir -Os $script:Os).updates.status | Should -Be 'in progress'
        $off = New-Folder @{ 'updates.json' = '{ "windowsUpdate": false }' }
        (Get-InstallReceipt -Folder $off -Os $script:Os).updates.status | Should -Be 'off'
    }
}

Describe 'ConvertTo-ReceiptText' {
    It 'lists the patch level, failed apps and the stick version' {
        $dir = New-Folder @{
            'build.json'       = '{ "version": "1.0.0", "builtAt": "2026-12-07T19:00:00Z" }'
            'apps.json'        = '[ "Mozilla.Firefox", "7zip.7zip" ]'
            'apps-result.json' = '[ { "Id": "Mozilla.Firefox", "ExitCode": 0, "Ok": true }, { "Id": "7zip.7zip", "ExitCode": 1603, "Ok": false } ]'
        }
        $text = ConvertTo-ReceiptText -Receipt (Get-InstallReceipt -Folder $dir -Os $script:Os)
        $text | Should -BeLike '*Computer:    PC-01*'
        $text | Should -BeLike '*Serial:      PF123456*'
        $text | Should -BeLike '*OS:          Microsoft Windows 11 Pro 24H2*'
        $text | Should -BeLike '*Patch level: build 26100.2605*'
        $text | Should -BeLike '*Stick:       OnOffBoarder 1.0.0, built 2026-12-07T19:00:00Z*'
        $text | Should -BeLike '*Apps (2, 1 failed):*'
        $text | Should -BeLike '*7zip.7zip*FAILED (exit code 1603)*'
    }
}
