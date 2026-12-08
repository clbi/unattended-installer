#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Runs the creators in -Validate mode, offline.
BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $creators = @{
        windows = Join-Path $repoRoot 'windows/New-WindowsUsb.ps1'
        ubuntu  = Join-Path $repoRoot 'ubuntu/New-UbuntuUsb.ps1'
        rhel    = Join-Path $repoRoot 'rhel/New-RhelUsb.ps1'
    }
    function Invoke-Validate([string]$Os, [string]$ConfigPath) {
        $output = & $creators[$Os] -Validate -SkipOnlineChecks -ConfigPath $ConfigPath 6>&1 | Out-String
        return @{ ExitCode = $LASTEXITCODE; Output = $output }
    }
}

Describe '-Validate' {
    It 'passes the example config for <_>' -TestCases @('windows', 'ubuntu', 'rhel') {
        $r = Invoke-Validate $_ (Join-Path $repoRoot "config/$_.example.json")
        $r.Output | Should -BeLike '*No errors*'
        $r.ExitCode | Should -Be 0
    }

    It 'fails with every problem listed for <_>' -TestCases @('windows', 'ubuntu', 'rhel') {
        $p = Join-Path $TestDrive "$_-bad.json"
        Set-Content -LiteralPath $p -Value '{ "computerName": "bad name!", "acount": { "name": "localadmin" }, "disk": { "wipe": "yes" } }'
        $r = Invoke-Validate $_ $p
        $r.ExitCode | Should -Be 1
        $r.Output | Should -BeLike "*acount: unknown key*Did you mean 'account'?*"
        $r.Output | Should -BeLike '*disk.wipe*'
        $r.Output | Should -BeLike '*computerName*'
    }

    It 'warns about a plain text password for <_>' -TestCases @('windows', 'ubuntu', 'rhel') {
        $p = Join-Path $TestDrive "$_-pw.json"
        Set-Content -LiteralPath $p -Value '{ "account": { "name": "localadmin", "password": "Secret123!" } }'
        $r = Invoke-Validate $_ $p
        $r.ExitCode | Should -Be 0
        $r.Output | Should -BeLike '*WARNING*account.password is in plain text*'
    }

    It 'fails clearly for broken JSON' {
        $p = Join-Path $TestDrive 'broken.json'
        Set-Content -LiteralPath $p -Value '{ "apps": [ }'
        $r = Invoke-Validate windows $p
        $r.ExitCode | Should -Be 1
        $r.Output | Should -BeLike '*Not valid JSON*'
    }
}
