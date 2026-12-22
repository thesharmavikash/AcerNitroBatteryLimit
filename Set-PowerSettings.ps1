[CmdletBinding()]
param(
    [ValidateRange(0, 71582788)][int]$ScreenMinutes = 60,
    [ValidateRange(0, 71582788)][int]$SleepMinutes = 0,
    [ValidateRange(0, 71582788)][int]$SleepMinutesDC = 15,
    [ValidateSet(0, 1, 2, 3)][int]$LidAction = 1,
    [ValidateSet('AC','DC','Both')][string]$Source='Both',
    [switch]$TimersOnly,
    [switch]$Interactive,
    [switch]$Restore,
    [switch]$VerifyOnly,
    [string]$BackupPath
)
# SleepMinutes applies to AC; SleepMinutesDC applies to battery (default 15 min so unplugged laptops don't drain). Timeout 0 = never.
# Lid: 0 = nothing, 1 = sleep, 2 = hibernate, 3 = shut down.
# -Restore restores the first saved settings; -VerifyOnly makes no changes.
$ErrorActionPreference = 'Stop'


function Invoke-PowerCfg {
    param([string[]]$Arguments)
    $output = & powercfg.exe @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "powercfg $($Arguments -join ' ') failed: $($output -join ' ')"
    }
    return ($output -join "`n")
}

function Read-Setting {
    param([string]$Scheme, [string]$Group, [string]$Setting)
    $output = Invoke-PowerCfg -Arguments @('/qh', $Scheme, $Group, $Setting)
    $values = [regex]::Matches($output, '0x[0-9a-fA-F]{8}')
    if ($values.Count -lt 2) { throw "Cannot read $Group/$Setting." }
    # The final two hex values are current AC and DC indices, regardless of UI language.
    return @(
        [Convert]::ToUInt32($values[$values.Count - 2].Value.Substring(2), 16)
        [Convert]::ToUInt32($values[$values.Count - 1].Value.Substring(2), 16)
    )
}

try {
    if ($Restore -and $VerifyOnly) { throw 'Use -Restore or -VerifyOnly, not both.' }
    if ($Interactive) {
        if ($Restore -or $VerifyOnly) { throw 'Interactive mode is for setting timers.' }
        $TimersOnly=$true
        Write-Host 'Change display and sleep timers. AC means plugged in. DC means running on battery.'
        $choice=(Read-Host 'Choose AC, DC or Both (blank cancels)').Trim()
        if (!$choice) { return }
        $Source=$choice
        function Read-Minutes($Prompt) {
            $answer=Read-Host "$Prompt in minutes (0 for never)"
            if ($answer -notmatch '^[0-9]+$' -or [long]$answer -gt 71582788) { throw 'Enter whole minutes from 0 to 71582788.' }
            [int]$answer
        }
        $ScreenMinutes=Read-Minutes 'Dim and turn off screen'
        if ($Source -ne 'DC') { $SleepMinutes=Read-Minutes 'Sleep on AC' }
        if ($Source -ne 'AC') { $SleepMinutesDC=Read-Minutes 'Sleep on DC' }
        if ((Read-Host "Apply these timers to $Source only? (Y/N)") -ne 'Y') { return }
    }
    $active = Invoke-PowerCfg -Arguments @('/getactivescheme')
    $schemeMatch = [regex]::Match($active, '[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}')
    if (-not $schemeMatch.Success) { throw 'Cannot identify the active power scheme.' }
    $scheme = $schemeMatch.Value
    if (!$BackupPath) {
        $BackupPath=Join-Path $PSScriptRoot "PowerSettings.$scheme.backup.json"
        $legacy=Join-Path $PSScriptRoot 'PowerSettings.backup.json'
        if (!$VerifyOnly -and !(Test-Path -LiteralPath $BackupPath) -and (Test-Path -LiteralPath $legacy)) {
            if ((Get-Content -LiteralPath $legacy -Raw | ConvertFrom-Json).Scheme -eq $scheme) { $BackupPath=$legacy }
        }
    }
    $settings = @(
        [pscustomobject]@{ Group = 'SUB_VIDEO'; Setting = 'VIDEOIDLE'; AC = [uint32]($ScreenMinutes * 60); DC = [uint32]($ScreenMinutes * 60) }
        [pscustomobject]@{ Group = 'SUB_VIDEO'; Setting = 'VIDEODIM'; AC = [uint32]($ScreenMinutes * 60); DC = [uint32]($ScreenMinutes * 60) }
        [pscustomobject]@{ Group = 'SUB_SLEEP'; Setting = 'STANDBYIDLE'; AC = [uint32]($SleepMinutes * 60); DC = [uint32]($SleepMinutesDC * 60) }
        [pscustomobject]@{ Group = 'SUB_BUTTONS'; Setting = 'LIDACTION'; AC = [uint32]$LidAction; DC = [uint32]$LidAction }
    )
    if ($Restore -or (!$VerifyOnly -and (Test-Path -LiteralPath $BackupPath))) {
        $backup = Get-Content -LiteralPath $BackupPath -Raw | ConvertFrom-Json
        if ($backup.Version -ne 1 -or $backup.Scheme -ne $scheme) {
            throw 'Backup version or active power scheme does not match. Activate the backed-up scheme before restoring.'
        }
        if (@($backup.Settings).Count -ne $settings.Count) { throw 'Invalid backup settings.' }
        foreach ($item in $settings) {
            $saved = @($backup.Settings | Where-Object { $_.Group -eq $item.Group -and $_.Setting -eq $item.Setting })
            if ($saved.Count -ne 1 -or $null -eq $saved[0].AC -or $null -eq $saved[0].DC) { throw 'Incomplete backup.' }
            $ac = [uint32]$saved[0].AC
            $dc = [uint32]$saved[0].DC
            if ($item.Setting -eq 'LIDACTION' -and ($ac -gt 3 -or $dc -gt 3)) { throw 'Invalid lid action in backup.' }
            if ($Restore) { $item.AC=$ac; $item.DC=$dc }
        }
    }
    elseif (-not $VerifyOnly -and -not (Test-Path -LiteralPath $BackupPath)) {
        $original = foreach ($item in $settings) {
            $values = Read-Setting $scheme $item.Group $item.Setting
            [pscustomobject]@{ Group = $item.Group; Setting = $item.Setting; AC = $values[0]; DC = $values[1] }
        }
        $json = [pscustomobject]@{ Version = 1; Scheme = $scheme; SavedAt = (Get-Date).ToString('o'); Settings = @($original) } | ConvertTo-Json -Depth 4
        # CreateNew prevents accidentally replacing an existing restore point.
        $stream = [IO.File]::Open($BackupPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($json)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally { $stream.Dispose() }
        Write-Host "Backup saved: $BackupPath"
    }
    if ($TimersOnly) { $settings=@($settings | Where-Object Setting -ne 'LIDACTION') }
    if (-not $VerifyOnly) {
        foreach ($item in $settings) {
            if ($Source -ne 'DC') { $null = Invoke-PowerCfg -Arguments @('/setacvalueindex', $scheme, $item.Group, $item.Setting, [string]$item.AC) }
            if ($Source -ne 'AC') { $null = Invoke-PowerCfg -Arguments @('/setdcvalueindex', $scheme, $item.Group, $item.Setting, [string]$item.DC) }
        }
        $null = Invoke-PowerCfg -Arguments @('/setactive', $scheme)
    }
    foreach ($item in $settings) {
        $values = Read-Setting $scheme $item.Group $item.Setting
        if (($Source -ne 'DC' -and $values[0] -ne $item.AC) -or ($Source -ne 'AC' -and $values[1] -ne $item.DC)) {
            throw "Verification failed for $($item.Setting): AC=$($values[0]), DC=$($values[1])."
        }
        Write-Host "[OK] $($item.Setting): AC=$($values[0]), DC=$($values[1])" -ForegroundColor Green
    }
    Write-Host "Power settings verified for $Source. Timeout values above are seconds." -ForegroundColor Cyan
} catch {
    Write-Error "Power settings failed: $($_.Exception.Message) Settings may be partially applied; use -Restore with a valid backup to recover." -ErrorAction Continue
    exit 1
}


