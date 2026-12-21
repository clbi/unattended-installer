<#
.SYNOPSIS
    Brings a freshly installed PC fully up to date. Written to C:\OnOffBoarder
    by Windows Setup and started at first logon (after the apps).
.DESCRIPTION
    1. Applies any offline update packages (.msu / .cab) that were put on the
       USB stick, in name order, with DISM.
    2. Runs Windows Update through the built-in Windows Update Agent (no extra
       modules needed): search, download, install.
    3. If an update needs a restart, registers a startup task that runs this
       script again as SYSTEM, and restarts. This repeats until no updates are
       left or updates.json's maxRounds is reached, then the task removes itself.

    Everything is logged to install-updates.log next to this script. Run the
    script again by hand at any time; it picks up where it left off.
#>
[CmdletBinding()]
param(
    [string]$SettingsPath,
    [string]$StatePath,
    [string]$PackagesPath,
    [string]$LogPath,
    [int]$WaitForNetworkSeconds = 900,
    [int]$RestartDelaySeconds = 60
)

# The defaults are set below: started with -File, Windows PowerShell 5.1 leaves
# $PSScriptRoot empty in param() of a script with CmdletBinding.
if (-not $SettingsPath) { $SettingsPath = Join-Path $PSScriptRoot 'updates.json' }
if (-not $StatePath) { $StatePath = Join-Path $PSScriptRoot 'updates-state.json' }
if (-not $PackagesPath) { $PackagesPath = Join-Path $PSScriptRoot 'updates' }
if (-not $LogPath) { $LogPath = Join-Path $PSScriptRoot 'install-updates.log' }

$script:TaskName = 'OnOffBoarder-Updates'

function Read-UpdateSettings {
    param([Parameter(Mandatory)][string]$Path)
    $s = @{ windowsUpdate = $true; includeDrivers = $false; maxRounds = 5 }
    if (Test-Path -LiteralPath $Path) {
        $raw = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        foreach ($k in @('windowsUpdate', 'includeDrivers', 'maxRounds')) {
            if ($raw.PSObject.Properties[$k]) { $s[$k] = $raw.$k }
        }
    }
    $s.maxRounds = [int]$s.maxRounds
    return $s
}

function Read-UpdateState {
    param([Parameter(Mandatory)][string]$Path)
    $state = @{ round = 0; offlineDone = @(); finished = $false; installed = @(); result = '' }
    if (Test-Path -LiteralPath $Path) {
        $raw = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        if ($raw.PSObject.Properties['round']) { $state.round = [int]$raw.round }
        if ($raw.PSObject.Properties['offlineDone']) { $state.offlineDone = @($raw.offlineDone | Where-Object { $_ }) }
        if ($raw.PSObject.Properties['finished']) { $state.finished = [bool]$raw.finished }
        if ($raw.PSObject.Properties['installed']) { $state.installed = @($raw.installed | Where-Object { $_ }) }
        if ($raw.PSObject.Properties['result']) { $state.result = [string]$raw.result }
    }
    return $state
}

function Write-UpdateState {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][hashtable]$State)
    $obj = [ordered]@{
        round       = $State.round
        offlineDone = @($State.offlineDone)
        finished    = $State.finished
        installed   = @($State.installed)
        result      = [string]$State.result
    }
    Set-Content -LiteralPath $Path -Value (ConvertTo-Json -InputObject $obj -Depth 3) -Encoding UTF8
}

function Get-PendingOfflinePackages {
    <# Offline packages not yet applied, in name order (name them 01-..., 02-... to control order). #>
    param([Parameter(Mandatory)][string]$Path, [string[]]$Done = @())
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    $files = Get-ChildItem -LiteralPath $Path -File |
        Where-Object { $_.Extension -in @('.msu', '.cab') -and $_.Name -notin $Done } |
        Sort-Object Name
    return @($files)
}

function Get-UpdateSearchCriteria {
    param([bool]$IncludeDrivers)
    if ($IncludeDrivers) { return 'IsInstalled=0 and IsHidden=0' }
    return "IsInstalled=0 and IsHidden=0 and Type='Software'"
}

function Test-DismRebootCode {
    <# DISM exit codes: 0 ok, 3010 ok but restart needed. 0x800f081e (-2146498530) = not applicable. #>
    param([int]$Code)
    return @{
        Ok             = ($Code -in @(0, 3010, -2146498530))
        RebootRequired = ($Code -eq 3010)
    }
}

function Get-NextUpdateStep {
    <#
    Decides what to do after an update round.
    Returns 'done', 'restart' or 'give-up'.
    #>
    param(
        [Parameter(Mandatory)][int]$Round,
        [Parameter(Mandatory)][int]$MaxRounds,
        [Parameter(Mandatory)][int]$InstalledCount,
        [Parameter(Mandatory)][bool]$RebootRequired
    )
    if (-not $RebootRequired) {
        if ($InstalledCount -eq 0) { return 'done' }
        # Installed something without a restart: search again in the same run.
        if ($Round -ge $MaxRounds) { return 'give-up' }
        return 'again'
    }
    if ($Round -ge $MaxRounds) { return 'give-up' }
    return 'restart'
}

function Install-OfflinePackages {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][hashtable]$State)
    $reboot = $false
    foreach ($pkg in (Get-PendingOfflinePackages -Path $Path -Done $State.offlineDone)) {
        Write-Host "Applying offline package $($pkg.Name)..."
        & dism.exe /Online /Add-Package "/PackagePath:$($pkg.FullName)" /Quiet /NoRestart | Out-Host
        $r = Test-DismRebootCode -Code $LASTEXITCODE
        if ($r.Ok) {
            $State.offlineDone = @($State.offlineDone) + $pkg.Name
            $State.installed = @($State.installed) + "$($pkg.Name) (offline package)"
            if ($r.RebootRequired) { $reboot = $true }
        }
        else {
            Write-Warning "$($pkg.Name) failed with DISM exit code $LASTEXITCODE. Windows Update will try to cover it."
            $State.offlineDone = @($State.offlineDone) + $pkg.Name
        }
    }
    return $reboot
}

function Invoke-WindowsUpdateRound {
    <# One search/download/install pass with the Windows Update Agent. #>
    param([bool]$IncludeDrivers)
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'OnOffBoarder'
    $searcher = $session.CreateUpdateSearcher()
    $criteria = Get-UpdateSearchCriteria -IncludeDrivers $IncludeDrivers
    Write-Host "Searching Windows Update ($criteria)..."
    $found = $searcher.Search($criteria).Updates

    $toInstall = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $found) {
        if ($u.InstallationBehavior.CanRequestUserInput) { Write-Host "Skipping interactive update: $($u.Title)"; continue }
        if (-not $u.EulaAccepted) { $u.AcceptEula() }
        Write-Host " - $($u.Title)"
        [void]$toInstall.Add($u)
    }
    if ($toInstall.Count -eq 0) {
        return @{ Installed = 0; RebootRequired = $false; Titles = @() }
    }

    Write-Host "Downloading $($toInstall.Count) update(s)..."
    $dl = $session.CreateUpdateDownloader()
    $dl.Updates = $toInstall
    [void]$dl.Download()

    $ready = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $toInstall) { if ($u.IsDownloaded) { [void]$ready.Add($u) } }
    if ($ready.Count -eq 0) { throw 'No updates could be downloaded.' }

    Write-Host "Installing $($ready.Count) update(s)..."
    $inst = $session.CreateUpdateInstaller()
    $inst.Updates = $ready
    $result = $inst.Install()
    $titles = @()
    for ($i = 0; $i -lt $ready.Count; $i++) {
        # ResultCode 2 = succeeded, 3 = succeeded with errors, 4 = failed, 5 = aborted.
        $code = $result.GetUpdateResult($i).ResultCode
        Write-Host ("   [{0}] {1}" -f $code, $ready.Item($i).Title)
        if ($code -in @(2, 3)) { $titles += [string]$ready.Item($i).Title }
        else { $titles += "FAILED (result $code): $($ready.Item($i).Title)" }
    }
    return @{ Installed = $ready.Count; RebootRequired = [bool]$result.RebootRequired; Titles = $titles }
}

function Wait-WindowsUpdateReachable {
    param([int]$TimeoutSeconds)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $null = [System.Net.Dns]::GetHostAddresses('download.windowsupdate.com')
            return $true
        }
        catch { Write-Host 'No network yet, waiting...'; Start-Sleep -Seconds 15 }
    }
    return $false
}

function Register-ResumeTask {
    param([Parameter(Mandatory)][string]$ScriptPath)
    $tr = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
    & schtasks.exe /Create /TN $script:TaskName /SC ONSTART /RU SYSTEM /RL HIGHEST /TR $tr /F | Out-Host
}

function Unregister-ResumeTask {
    & schtasks.exe /Query /TN $script:TaskName *> $null
    if ($LASTEXITCODE -eq 0) { & schtasks.exe /Delete /TN $script:TaskName /F | Out-Host }
}

if ($MyInvocation.InvocationName -ne '.') {
    Start-Transcript -Path $LogPath -Append | Out-Null
    $exitCode = 0
    try {
        $settings = Read-UpdateSettings -Path $SettingsPath
        $state = Read-UpdateState -Path $StatePath
        if ($state.finished) { Write-Host 'Updates already finished. Delete updates-state.json to run again.'; Unregister-ResumeTask; return }

        $reboot = Install-OfflinePackages -Path $PackagesPath -State $state
        Write-UpdateState -Path $StatePath -State $state

        $step = 'done'
        if ($reboot) {
            $state.round++
            $step = Get-NextUpdateStep -Round $state.round -MaxRounds $settings.maxRounds -InstalledCount 1 -RebootRequired $true
        }
        elseif ($settings.windowsUpdate) {
            if (-not (Wait-WindowsUpdateReachable -TimeoutSeconds $WaitForNetworkSeconds)) {
                Write-Warning 'No network: Windows Update skipped. It will run on its normal schedule, or run this script again.'
                $state.result = 'skipped: no network'
                Write-UpdateState -Path $StatePath -State $state
                $exitCode = 1
            }
            else {
                do {
                    $state.round++
                    $r = Invoke-WindowsUpdateRound -IncludeDrivers $settings.includeDrivers
                    $state.installed = @($state.installed) + @($r.Titles)
                    Write-UpdateState -Path $StatePath -State $state
                    $step = Get-NextUpdateStep -Round $state.round -MaxRounds $settings.maxRounds -InstalledCount $r.Installed -RebootRequired $r.RebootRequired
                } while ($step -eq 'again')
            }
        }

        switch ($step) {
            'restart' {
                Register-ResumeTask -ScriptPath $PSCommandPath
                Write-UpdateState -Path $StatePath -State $state
                Write-Host "Restarting in $RestartDelaySeconds seconds to finish updates (round $($state.round) of $($settings.maxRounds))..."
                & shutdown.exe /r /t $RestartDelaySeconds /c 'OnOffBoarder: restarting to finish Windows updates' /d p:2:17
            }
            'give-up' {
                Write-Warning "Stopped after $($state.round) rounds (updates.maxRounds). Windows Update will finish the rest on its normal schedule."
                $state.finished = $true
                $state.result = "stopped after maxRounds ($($settings.maxRounds)), more updates may be left"
                Write-UpdateState -Path $StatePath -State $state
                Unregister-ResumeTask
            }
            default {
                if ($exitCode -eq 0) {
                    Write-Host 'Windows is up to date.'
                    $state.finished = $true
                    $state.result = 'up to date'
                    Write-UpdateState -Path $StatePath -State $state
                }
                Unregister-ResumeTask
            }
        }
    }
    catch {
        Write-Warning "Updates failed: $($_.Exception.Message). Run this script again: $PSCommandPath"
        $exitCode = 2
    }
    finally {
        Stop-Transcript | Out-Null
    }
    # Refresh the install receipt now that the updates are done (not before a restart:
    # the receipt written at first logon already says "in progress").
    if ($step -ne 'restart') {
        $receiptScript = Join-Path $PSScriptRoot 'Write-InstallReceipt.ps1'
        if (Test-Path -LiteralPath $receiptScript) {
            try { & $receiptScript } catch { Write-Warning "Could not write the install receipt: $($_.Exception.Message)" }
        }
    }
    exit $exitCode
}
