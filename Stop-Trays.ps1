function Stop-BatteryTrays($InstalledDir) {
    $entries=@(
        (Join-Path $PSScriptRoot 'BatteryLimit.ps1')
        (Join-Path $InstalledDir 'BatteryLimit.ps1')
    )
    foreach ($proc in Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'") {
        if ($proc.CommandLine -match '(?i)\s-File\s+"?([^"]+?\.ps1)"?\s+-Mode\s+tray(?:\s|$)' -and $Matches[1] -in $entries) {
            $target=Get-Process -Id $proc.ProcessId -ErrorAction SilentlyContinue
            if ($target) {
                $target | Stop-Process -Force
                if (!$target.WaitForExit(5000)) { throw 'Previous tray did not exit.' }
            }
        }
    }
}
