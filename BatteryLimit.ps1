param(
    [ValidateSet('status','on','off','apply','tray','travel','diagnostics','report','import','export')]
    [string]$Mode='status',
    [string]$Path,
    [switch]$Pause
)
$ErrorActionPreference='Stop'
$homeDir=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BatteryLimit'
$entry=Join-Path $homeDir 'BatteryLimit.ps1'
if ($PSScriptRoot -ne $homeDir -and (Test-Path -LiteralPath $entry)) {
    & $entry @PSBoundParameters
    return
}
$principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $cmd="-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Mode $Mode"
    if ($Path) { $cmd+=" -Path `"$([IO.Path]::GetFullPath($Path))`"" }
    if ($Mode -eq 'tray') { $cmd="-WindowStyle Hidden $cmd" } else { $cmd+=' -Pause' }
    Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs -ArgumentList $cmd
    return
}
. (Join-Path $PSScriptRoot 'Core.ps1')
try {
    $null=[IO.Directory]::CreateDirectory($DataDir)
    if (!(Test-Path -LiteralPath $SettingsPath) -and (Test-Path -LiteralPath "$PSScriptRoot\settings.json")) {
        Write-AtomicJson $SettingsPath (Read-Preference "$PSScriptRoot\settings.json")
    }
    switch ($Mode) {
        'tray' { . (Join-Path $PSScriptRoot 'Tray.ps1'); Start-Tray; return }
        'export' {
            if (!$Path) { $Path=Join-Path $DataDir 'preferences.json' }
            if (Test-Path -LiteralPath $Path) { throw 'Choose a new export filename.' }
            Write-AtomicJson $Path (Get-Settings)
            "Saved $Path"
            return
        }
        'import' { if (!$Path) { throw 'Specify -Path to a preferences file.' } }
        'diagnostics' {
            "Application folder  $PSScriptRoot"
            "Data folder         $DataDir"
            foreach ($name in 'BatteryLimitApply','BatteryLimitTray') {
                try { Get-ScheduledTask -TaskName $name -ErrorAction Stop | Format-Table TaskName,State,Actions }
                catch { "$name unavailable - $($_.Exception.Message)" }
            }
            Get-Settings | Format-List
            $Mode='status'
        }
        'report' {
            Save-Health (Get-Health)
            $rows=Import-Csv -LiteralPath (Join-Path $DataDir 'history.csv')
            $rows | Format-Table
            $rows | Group-Object {$_.Day.Substring(0,7)} | ForEach-Object {
                [pscustomobject]@{Month=$_.Name; Days=$_.Count; AverageHealthPct=[math]::Round(($_.Group | Measure-Object HealthPct -Average).Average,1)}
            } | Format-Table
            return
        }
    }
    $state=Invoke-LockedControl $Mode $Path
    if ($Mode -ne 'apply') {
        $battery=Get-BatteryInfo
        $battery | Format-List
        $state | Format-List Enabled,Wanted,Changed
        if ($state.TravelUntil -gt [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) {
            "Travel ends $([DateTimeOffset]::FromUnixTimeSeconds($state.TravelUntil).LocalDateTime)"
        }
        Get-Telemetry $battery | Format-List
        Get-Health | Format-List
    }
} catch {
    Write-Log "Failure: $($_.Exception.Message)"
    throw
} finally { if ($Pause) { $null=Read-Host 'Press Enter to close' } }


