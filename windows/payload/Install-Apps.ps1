<#
.SYNOPSIS
    Runs on the new PC at first logon and installs the apps listed in apps.json
    with winget. Written to C:\OnOffBoarder by Windows Setup.
.DESCRIPTION
    Waits for winget and the network to become available (App Installer is
    registered in the background after first logon), then installs each app.
    One failing app does not stop the others. A log is written next to this
    script.
#>
[CmdletBinding()]
param(
    [string]$AppsPath = (Join-Path $PSScriptRoot 'apps.json'),
    [string]$LogPath = (Join-Path $PSScriptRoot 'install-apps.log'),
    # Per-app results, read by Write-InstallReceipt.ps1.
    [string]$ResultPath = (Join-Path $PSScriptRoot 'apps-result.json'),
    [int]$WaitForWingetSeconds = 900
)

function Get-WingetInstallArguments {
    param(
        [Parameter(Mandatory)][string]$Id,
        [string]$Source = 'winget'
    )
    if ($Id -notmatch '^[A-Za-z0-9][A-Za-z0-9._+\-]*$') {
        throw "Invalid winget id '$Id'."
    }
    if ($Source -notin @('winget', 'msstore')) {
        throw "Invalid winget source '$Source'."
    }
    return @(
        'install', '--id', $Id, '--exact', '--source', $Source,
        '--silent', '--accept-package-agreements', '--accept-source-agreements',
        '--disable-interactivity'
    )
}

function Read-AppsManifest {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    $items = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $result = foreach ($item in @($items)) {
        if ($null -eq $item) { continue }
        if ($item -is [string]) { @{ id = $item; source = 'winget' } }
        else {
            $src = 'winget'
            if ($item.PSObject.Properties['source'] -and $item.source) { $src = [string]$item.source }
            @{ id = [string]$item.id; source = $src }
        }
    }
    return @($result)
}

function Write-AppsResult {
    param([Parameter(Mandatory)][string]$Path, [AllowEmptyCollection()][array]$Results)
    $list = @($Results | ForEach-Object { [ordered]@{ Id = $_.Id; ExitCode = $_.ExitCode; Ok = [bool]$_.Ok } })
    Set-Content -LiteralPath $Path -Value (ConvertTo-Json -InputObject $list -Depth 3) -Encoding UTF8
}

function Wait-Winget {
    param([int]$TimeoutSeconds)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $registered = $false
    while ((Get-Date) -lt $deadline) {
        $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
        if (-not $winget -and -not $registered) {
            Write-Host 'winget not found yet, asking Windows to register App Installer...'
            try {
                Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop
            }
            catch { Write-Host "Register failed (will keep waiting): $($_.Exception.Message)" }
            $registered = $true
        }
        if ($winget) {
            & $winget.Source source update --disable-interactivity *> $null
            if ($LASTEXITCODE -eq 0) { return $winget.Source }
            Write-Host 'winget found but sources could not update (no network yet?), retrying...'
        }
        Start-Sleep -Seconds 15
    }
    return $null
}

function Invoke-AppInstall {
    param([Parameter(Mandatory)][string]$Winget, [Parameter(Mandatory)][array]$Apps)
    $results = foreach ($app in $Apps) {
        Write-Host "Installing $($app.id) from $($app.source)..."
        $wingetArgs = Get-WingetInstallArguments -Id $app.id -Source $app.source
        & $Winget @wingetArgs
        $code = $LASTEXITCODE
        # 0 = installed. -1978335189 (0x8A15002B) = already installed / no applicable upgrade.
        $ok = ($code -eq 0 -or $code -eq -1978335189)
        [pscustomobject]@{ Id = $app.id; ExitCode = $code; Ok = $ok }
    }
    return @($results)
}

if ($MyInvocation.InvocationName -ne '.') {
    Start-Transcript -Path $LogPath -Append | Out-Null
    try {
        $apps = Read-AppsManifest -Path $AppsPath
        if ($apps.Count -eq 0) {
            Write-Host "No apps listed in $AppsPath, nothing to do."
            return
        }
        $winget = Wait-Winget -TimeoutSeconds $WaitForWingetSeconds
        if (-not $winget) {
            Write-Warning "winget did not become available within $WaitForWingetSeconds seconds. Run this script again later: $PSCommandPath"
            Write-AppsResult -Path $ResultPath -Results @($apps | ForEach-Object { [pscustomobject]@{ Id = $_.id; ExitCode = 'winget missing'; Ok = $false } })
            exit 1
        }
        $results = Invoke-AppInstall -Winget $winget -Apps $apps
        Write-AppsResult -Path $ResultPath -Results $results
        $results | Format-Table -AutoSize | Out-String | Write-Host
        $failed = @($results | Where-Object { -not $_.Ok })
        if ($failed.Count -gt 0) {
            Write-Warning "$($failed.Count) app(s) failed: $(($failed.Id) -join ', ')"
            exit 2
        }
        Write-Host 'All apps installed.'
    }
    finally {
        Stop-Transcript | Out-Null
    }
}
