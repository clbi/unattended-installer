#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Windows starts the payload scripts with powershell.exe -File, where Windows
# PowerShell 5.1 treats $PSScriptRoot in param() differently from dot-sourcing.
Describe 'Payload scripts started with -File' -Skip:(-not ($env:OS -eq 'Windows_NT')) {
    BeforeAll {
        $payload = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'windows/payload'
    }

    It '<Script> finds its files next to itself' -ForEach @(
        @{ Script = 'Install-Apps.ps1'; Log = 'install-apps.log'; Files = @{ 'apps.json' = '[]' } }
        @{ Script = 'Install-Updates.ps1'; Log = 'install-updates.log'; Files = @{ 'updates.json' = '{"windowsUpdate":false}'; 'updates-state.json' = '{"round":0,"offlineDone":[],"finished":true,"installed":[],"result":""}' } }
        @{ Script = 'Write-InstallReceipt.ps1'; Log = 'install-receipt.log'; Files = @{} }
    ) {
        $dir = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $dir | Out-Null
        Copy-Item (Join-Path $payload $Script) $dir
        foreach ($name in $Files.Keys) { Set-Content -LiteralPath (Join-Path $dir $name) -Value $Files[$name] }

        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dir $Script) 2>&1 | Out-String

        $LASTEXITCODE | Should -Be 0 -Because $out
        Join-Path $dir $Log | Should -Exist
    }
}
