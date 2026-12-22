# Read-only probe of GetBatteryFunctionData on the Acer BatteryControl WMI class. Changes nothing.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Start-Process powershell -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

$data = Join-Path (Split-Path -Parent $PSScriptRoot) 'Data'
$null = [IO.Directory]::CreateDirectory($data)
$log = Join-Path $data 'battery-probe-result.txt'
Start-Transcript -Path $log -Force | Out-Null

$i = Get-CimInstance -Namespace root\wmi -ClassName BatteryControl -ErrorAction Stop | Select-Object -First 1
"Instance: $($i.InstanceName)"

foreach ($mask in 1, 2, 3, 4) {
    foreach ($n in 3, 5, 6, 2, 4, 1, 7, 8, 0) {
        try {
            $r = Invoke-CimMethod -InputObject $i -MethodName GetBatteryFunctionData -Arguments @{
                uFunctionMask = [byte]$mask; uReservedIn = [byte[]]::new($n)
            } -ErrorAction Stop
            "mask=$mask reserved=$n -> ReturnCode: $($r.uReturnCode -join ',')"
            "  uBACSwitch   : $($r.uBACSwitch)"
            "  uBACStatus   : $($r.uBACStatus)"
            "  uBACStartTime: $($r.uBACStartTime -join ',')"
            "  uBACStopTime : $($r.uBACStopTime -join ',')"
            "  uReservedOut : $($r.uReservedOut -join ',')"
            break
        } catch {
            if ($n -eq 0) { "mask=$mask all sizes rejected: $($_.Exception.Message)" }
        }
    }
}

# Health status for both function bits, for comparison.
foreach ($q in 1, 2, 3) {
    try {
        $s = Invoke-CimMethod -InputObject $i -MethodName GetBatteryHealthControlStatus -Arguments @{
            uBatteryNo = [byte]1; uFunctionQuery = [byte]$q; uReserved = [byte[]](0, 0)
        } -ErrorAction Stop
        "query=$q -> list: $($s.uFunctionList) status: $($s.uFunctionStatus -join ',') return: $($s.uReturn -join ',')"
    } catch { "query=$q error: $($_.Exception.Message)" }
}

$b = Get-CimInstance Win32_Battery
"Battery: $($b.EstimatedChargeRemaining)%  Status: $($b.BatteryStatus)"

Stop-Transcript | Out-Null
"`nSaved to: $log"
Read-Host "`nPress Enter to close"
