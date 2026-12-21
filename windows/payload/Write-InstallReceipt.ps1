<#
.SYNOPSIS
    Writes an install receipt for this PC: what was installed, from which
    stick, and the Windows patch level. Written to C:\OnOffBoarder by Windows
    Setup and run at first logon, and again when the updates have finished.
.DESCRIPTION
    Writes receipt.txt and receipt.json next to this script. If the
    OnOffBoarder stick is still plugged in (a drive with
    onoffboarder-stick.json at its root), it also saves a copy to the stick's
    receipts folder as <computer>.txt and <computer>.json, so you collect the
    receipts of every PC you set up with the stick.

    Safe to run again by hand at any time.
#>
[CmdletBinding()]
param(
    [string]$Folder,
    [string]$LogPath
)

# The defaults are set below: started with -File, Windows PowerShell 5.1 leaves
# $PSScriptRoot empty in param() of a script with CmdletBinding.
if (-not $Folder) { $Folder = $PSScriptRoot }
if (-not $LogPath) { $LogPath = Join-Path $PSScriptRoot 'install-receipt.log' }

function Read-JsonOrNull {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json) } catch { return $null }
}

function Get-OsInfo {
    <# Windows edition, version and full build with patch level (UBR), such as 26100.2605. #>
    $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
    $bios = Get-CimInstance -ClassName Win32_BIOS -ErrorAction SilentlyContinue
    $build = ''
    $display = ''
    if ($cv) {
        $build = [string]$cv.CurrentBuild
        if ($cv.PSObject.Properties['UBR']) { $build = "$build.$($cv.UBR)" }
        if ($cv.PSObject.Properties['DisplayVersion']) { $display = [string]$cv.DisplayVersion }
    }
    $hotfixes = @(Get-HotFix -ErrorAction SilentlyContinue |
            Sort-Object { try { [datetime]$_.InstalledOn } catch { [datetime]::MinValue } } -Descending |
            Select-Object -First 10 | ForEach-Object { $_.HotFixID })
    return [ordered]@{
        name         = if ($os) { [string]$os.Caption } else { 'Windows' }
        version      = $display
        build        = $build
        computerName = $env:COMPUTERNAME
        manufacturer = if ($cs) { [string]$cs.Manufacturer } else { '' }
        model        = if ($cs) { [string]$cs.Model } else { '' }
        serialNumber = if ($bios) { [string]$bios.SerialNumber } else { '' }
        hotfixes     = $hotfixes
    }
}

function Get-InstallReceipt {
    <#
    .SYNOPSIS
        Collects the receipt from the files the other OnOffBoarder scripts leave
        in -Folder. -Os lets tests pass in fixed OS details.
    #>
    param(
        [Parameter(Mandatory)][string]$Folder,
        [System.Collections.IDictionary]$Os = (Get-OsInfo),
        [datetime]$Time = (Get-Date)
    )
    $build = Read-JsonOrNull (Join-Path $Folder 'build.json')
    $appsWanted = @(Read-JsonOrNull (Join-Path $Folder 'apps.json') | Where-Object { $_ })
    $appsResult = Read-JsonOrNull (Join-Path $Folder 'apps-result.json')
    $updSettings = Read-JsonOrNull (Join-Path $Folder 'updates.json')
    $updState = Read-JsonOrNull (Join-Path $Folder 'updates-state.json')

    $apps = foreach ($a in $appsWanted) {
        $id = if ($a -is [string]) { $a } else { [string]$a.id }
        $status = 'not run yet'
        if ($appsResult) {
            $r = @($appsResult | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
            if ($r) {
                if ($r.Ok) { $status = 'installed' } else { $status = "FAILED (exit code $($r.ExitCode))" }
            }
            else { $status = 'not run' }
        }
        [ordered]@{ id = $id; status = $status }
    }

    $updates = [ordered]@{ status = 'off'; rounds = 0; installed = @() }
    if ($updSettings -and ($updSettings.windowsUpdate -or (Test-Path -LiteralPath (Join-Path $Folder 'updates')))) {
        $updates.status = 'not run yet'
    }
    if ($updState) {
        $updates.rounds = [int]$updState.round
        if ($updState.PSObject.Properties['installed']) { $updates.installed = @($updState.installed | Where-Object { $_ }) }
        if ($updState.finished) {
            $updates.status = 'finished'
            if ($updState.PSObject.Properties['result'] -and $updState.result) { $updates.status = [string]$updState.result }
        }
        else { $updates.status = 'in progress' }
    }

    $builtWith = ''
    if ($build -and $build.PSObject.Properties['version']) {
        $builtWith = "OnOffBoarder $($build.version)"
        if ($build.PSObject.Properties['commit'] -and $build.commit) { $builtWith += " ($($build.commit))" }
        if ($build.PSObject.Properties['builtAt']) {
            # PowerShell 7 turns ISO dates in JSON into DateTime; keep the UTC text form.
            $at = $build.builtAt
            if ($at -is [datetime]) { $at = $at.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
            $builtWith += ", built $at"
        }
        if ($build.PSObject.Properties['config'] -and $build.config) { $builtWith += " from $($build.config)" }
    }

    return [ordered]@{
        receiptVersion = 1
        writtenAt      = $Time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        computer       = $Os.computerName
        os             = $Os
        builtWith      = $builtWith
        apps           = @($apps)
        updates        = $updates
    }
}

function ConvertTo-ReceiptText {
    <# The receipt as a short text an admin can read at a glance. #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Receipt)
    $os = $Receipt.os
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('OnOffBoarder install receipt')
    $lines.Add('============================')
    $lines.Add("Computer:    $($Receipt.computer)")
    if ($os.manufacturer -or $os.model) { $lines.Add("Hardware:    $($os.manufacturer) $($os.model)".TrimEnd()) }
    if ($os.serialNumber) { $lines.Add("Serial:      $($os.serialNumber)") }
    $lines.Add("Written:     $($Receipt.writtenAt)")
    $osLine = "$($os.name)"
    if ($os.version) { $osLine += " $($os.version)" }
    $lines.Add("OS:          $osLine")
    $lines.Add("Patch level: build $($os.build)")
    if (@($os.hotfixes).Count -gt 0) { $lines.Add("Hotfixes:    $(@($os.hotfixes) -join ', ')") }
    if ($Receipt.builtWith) { $lines.Add("Stick:       $($Receipt.builtWith)") }
    $lines.Add('')

    $apps = @($Receipt.apps)
    $failed = @($apps | Where-Object { $_.status -like 'FAILED*' })
    $lines.Add("Apps ($($apps.Count), $($failed.Count) failed):")
    if ($apps.Count -eq 0) { $lines.Add('  (none)') }
    foreach ($a in $apps) { $lines.Add(('  {0,-40} {1}' -f $a.id, $a.status)) }
    $lines.Add('')

    $u = $Receipt.updates
    $lines.Add("Windows Update: $($u.status) after $($u.rounds) round(s)")
    foreach ($t in @($u.installed)) { $lines.Add("  $t") }
    $lines.Add('')
    $lines.Add('Logs: C:\OnOffBoarder\install-apps.log, install-updates.log')
    return ($lines -join "`r`n") + "`r`n"
}

function Find-OnOffBoarderStick {
    <# Root folders of drives that have onoffboarder-stick.json, i.e. the stick. #>
    $roots = foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
        try {
            if ($d.IsReady -and $d.DriveType -in @('Removable', 'Fixed') -and
                (Test-Path -LiteralPath (Join-Path $d.RootDirectory.FullName 'onoffboarder-stick.json'))) {
                $d.RootDirectory.FullName
            }
        }
        catch { Write-Verbose "Skipping drive $($d.Name): $($_.Exception.Message)" }
    }
    return @($roots)
}

function Save-ReceiptToStick {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Json, [Parameter(Mandatory)][string]$Name)
    $saved = @()
    foreach ($root in (Find-OnOffBoarderStick)) {
        try {
            $dir = Join-Path $root 'receipts'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $dir "$Name.txt") -Value $Text -Encoding UTF8 -NoNewline
            Set-Content -LiteralPath (Join-Path $dir "$Name.json") -Value $Json -Encoding UTF8
            $saved += $dir
        }
        catch { Write-Warning "Could not save the receipt to $($root): $($_.Exception.Message)" }
    }
    return $saved
}

if ($MyInvocation.InvocationName -ne '.') {
    Start-Transcript -Path $LogPath -Append | Out-Null
    try {
        $receipt = Get-InstallReceipt -Folder $Folder
        $text = ConvertTo-ReceiptText -Receipt $receipt
        $json = ConvertTo-Json -InputObject $receipt -Depth 5
        Set-Content -LiteralPath (Join-Path $Folder 'receipt.txt') -Value $text -Encoding UTF8 -NoNewline
        Set-Content -LiteralPath (Join-Path $Folder 'receipt.json') -Value $json -Encoding UTF8
        Write-Host $text
        # One file per PC, overwritten when the receipt is written again after the updates.
        $name = $env:COMPUTERNAME
        $saved = @(Save-ReceiptToStick -Text $text -Json $json -Name $name)
        if ($saved.Count -gt 0) { Write-Host "Saved a copy to $($saved -join ', ')" }
        else { Write-Host 'The OnOffBoarder stick is not plugged in; the receipt is only in C:\OnOffBoarder.' }
    }
    catch {
        Write-Warning "Could not write the receipt: $($_.Exception.Message)"
    }
    finally {
        Stop-Transcript | Out-Null
    }
}
