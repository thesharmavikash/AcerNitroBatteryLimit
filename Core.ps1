function Write-Log([string]$Message) {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Message
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            if ((Test-Path -LiteralPath $script:LogPath) -and ((Get-Item -LiteralPath $script:LogPath).Length -gt $script:MaxLogBytes)) {
                $tail = Get-Content -LiteralPath $script:LogPath -Tail $script:KeepLogLines -ErrorAction SilentlyContinue
                if ($tail) { [System.IO.File]::WriteAllLines($script:LogPath, $tail) }
            }
            [System.IO.File]::AppendAllText($script:LogPath, "$line`r`n")
            break
        } catch {
            Start-Sleep -Milliseconds 50
        }
    }
    if ($Mode -ne 'tray') { Write-Host $line }
}

function Get-BatteryControl {
    $i = Get-CimInstance -Namespace root\wmi -OperationTimeoutSec 12 -ClassName BatteryControl -ErrorAction Stop | Select-Object -First 1
    if (-not $i) { throw 'Acer BatteryControl WMI interface not found on this machine.' }
    return $i
}

function Get-LimitState {
    # Returns Supported (firmware has health mode) and Enabled (limit currently on).
    $r = Invoke-CimMethod -OperationTimeoutSec 12 -InputObject (Get-BatteryControl) -MethodName GetBatteryHealthControlStatus -Arguments @{
        uBatteryNo     = [byte]1
        uFunctionQuery = [byte]1
        uReserved      = [byte[]](0, 0)
    }
    if ($null -eq $r.uReturn -or $null -eq $r.uFunctionStatus) { throw 'Incomplete firmware response.' }
    if ($r.uReturn[0] -ne 0) { throw "GetBatteryHealthControlStatus failed, code $($r.uReturn[0])" }
    [pscustomobject]@{
        Supported = (($r.uFunctionList -band 1) -ne 0)
        Enabled   = ($r.uFunctionStatus[0] -ne 0)
    }
}

function Set-Limit([bool]$On) {
    $value = 0; if ($On) { $value = 1 }
    $r = Invoke-CimMethod -OperationTimeoutSec 12 -InputObject (Get-BatteryControl) -MethodName SetBatteryHealthControl -Arguments @{
        uBatteryNo      = [byte]1
        uFunctionMask   = [byte]1
        uFunctionStatus = [byte]$value
        uReservedIn     = [byte[]]::new(5)
    }
    if ($r.uReturn -ne 0) { throw "SetBatteryHealthControl failed, code $($r.uReturn)" }
    Write-Log "limit set to $(if ($On) { 'ON' } else { 'OFF' })"
}



$ErrorActionPreference = 'Stop'
$DataDir = if ($PSScriptRoot) {
    Join-Path $PSScriptRoot 'Data'
} else {
    Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BatteryLimit\Data'
}
$SettingsPath = Join-Path $DataDir 'settings.json'
$LogPath = Join-Path $DataDir 'log.txt'
$MaxLogBytes = 102400
$KeepLogLines = 200
$script:cached = $null
$script:rates = @()

function Write-AtomicJson($Path,$Value) {
    $tmp = "$Path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp,(ConvertTo-Json -InputObject $Value -Depth 7))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp,$Path,"$Path.bak") }
        else { [IO.File]::Move($tmp,$Path) }
    } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
}

function Read-Preference($Path) {
    $s = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    if ($s -isnot [pscustomobject] -or $s.limit -isnot [bool]) { throw "Invalid limit in $Path" }
    $until = $s.travelUntil
    if ($null -ne $until -and (($until -isnot [long] -and $until -isnot [int]) -or $until -lt 0 -or $until -gt 253402300799 -or ($until -gt 0 -and !$s.limit))) {
        throw "Invalid travel expiry in $Path"
    }
    [pscustomobject]@{limit=$s.limit; travelUntil=[long]$until}
}

function Get-Settings {
    $exists = Test-Path -LiteralPath $SettingsPath -ErrorAction Stop
    $file = [IO.FileInfo]::new($SettingsPath)
    if (!$exists) {
        if ($script:cached -or (Test-Path -LiteralPath "$SettingsPath.bak")) { throw 'Settings missing. Restore settings.json from backup.' }
        return [pscustomobject]@{limit=$true;travelUntil=0}
    }
    if (!$script:cached -or $script:stamp -ne $file.LastWriteTimeUtc) {
        $script:cached = Read-Preference $SettingsPath
        $script:stamp = $file.LastWriteTimeUtc
    }
    $script:cached
}

function Get-Wanted($Preference,[long]$Now) {
    $Preference.limit -and $Preference.travelUntil -le $Now
}

function Get-BatteryInfo {
    if (!('BatteryNative' -as [type])) {
        Add-Type -TypeDefinition @"
using System.Runtime.InteropServices;
public static class BatteryNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct Status {
        public byte AC, Flags, Percent, Saver;
        public int Life, FullLife;
    }
    [DllImport("kernel32.dll")]
    public static extern bool GetSystemPowerStatus(out Status status);
}
"@
    }
    $b = New-Object BatteryNative+Status
    if (![BatteryNative]::GetSystemPowerStatus([ref]$b)) { throw 'Cannot read power status.' }
    [pscustomobject]@{
        Percent = if ($b.Percent -le 100) { [int]$b.Percent } else { -1 }
        Source = switch ($b.AC) { 0 {'battery'} 1 {'AC'} default {'unknown'} }
    }
}

function Get-Metric($Class) {
    Get-CimInstance -Namespace root\wmi -ClassName $Class -OperationTimeoutSec 6 -ErrorAction SilentlyContinue | Select-Object -First 1
}

function Get-Telemetry($Battery) {
    $bs = Get-Metric BatteryStatus
    $power = 'Power unavailable'
    $runtime = ''
    if ($bs -and $bs.DischargeRate -gt 0 -and $bs.DischargeRate -lt 4294967295) {
        $power = '{0:N1} W discharge' -f ($bs.DischargeRate/1000)
        $script:rates = @($script:rates + $bs.DischargeRate | Select-Object -Last 5)
        if ($bs.RemainingCapacity -gt 0 -and $bs.RemainingCapacity -lt 4294967295 -and $Battery.Source -eq 'battery') {
            $runtime = 'about {0:N0} min left' -f (60.0*$bs.RemainingCapacity/($script:rates | Measure-Object -Average).Average)
        }
    } else {
        $script:rates = @()
        if ($bs -and $bs.ChargeRate -gt 0 -and $bs.ChargeRate -lt 4294967295) { $power = '{0:N1} W charge' -f ($bs.ChargeRate/1000) }
        elseif ($bs -and $bs.ChargeRate -eq 0 -and $bs.DischargeRate -eq 0) { $power = 'Idle' }
    }
    if ($bs.Voltage -gt 0 -and $bs.Voltage -lt 4294967295) { $power += ' ({0:N2} V)' -f ($bs.Voltage/1000) }
    [pscustomobject]@{Power=$power; Runtime=$runtime}
}

function Get-Health {
    $full = (Get-Metric BatteryFullChargedCapacity).FullChargedCapacity
    $design = (Get-Metric BatteryStaticData).DesignedCapacity
    if ($full -gt 0 -and $design -gt 0 -and $full -lt 4294967295 -and $design -lt 4294967295) {
        [pscustomobject]@{Day=(Get-Date -Format yyyy-MM-dd); FullMWh=$full; DesignMWh=$design; HealthPct=[math]::Round(100.0*$full/$design,1)}
    }
}

function Save-Health($Health) {
    if (!$Health) { return }
    $path = Join-Path $DataDir 'history.csv'
    if (!(Test-Path -LiteralPath $path) -or (Get-Content -LiteralPath $path -Tail 1) -notlike "*$($Health.Day)*") {
        $Health | Export-Csv -LiteralPath $path -Append -NoTypeInformation
    }
}

function Invoke-Control($Action,$Path) {
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $save = $Action -in 'on','off','travel','import'
    $pref = switch ($Action) {
        'on' { [pscustomobject]@{limit=$true;travelUntil=0} }
        'off' { [pscustomobject]@{limit=$false;travelUntil=0} }
        'travel' { [pscustomobject]@{limit=$true;travelUntil=$now+7200} }
        'import' { Read-Preference $Path }
        default { Get-Settings }
    }
    $wanted = Get-Wanted $pref $now
    $state = Get-LimitState
    if (!$state.Supported) { throw 'Firmware does not support health mode.' }
    $changed = $Action -ne 'status' -and $state.Enabled -ne $wanted
    if ($changed) {
        Set-Limit $wanted
        $state = Get-LimitState
        if (!$state.Supported -or $state.Enabled -ne $wanted) { throw 'Firmware did not confirm the requested setting.' }
    }
    if ($save) {
        try { Write-AtomicJson $SettingsPath $pref; $script:cached=$null }
        catch {
            if ($changed) { Set-Limit (!$wanted) }
            throw
        }
    }
    [pscustomobject]@{Enabled=$state.Enabled; Wanted=$wanted; Changed=$changed; TravelUntil=$pref.travelUntil}
}

function Invoke-LockedControl($Action,$Path) {
    $lock = [IO.File]::Open((Join-Path $DataDir 'control.lock'),'OpenOrCreate','ReadWrite','None')
    try { Invoke-Control $Action $Path } finally { $lock.Dispose() }
}




