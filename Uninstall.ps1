# Removes the scheduled tasks and stops the tray. Leaves the firmware limit as it is.
$ErrorActionPreference = 'Stop'

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

$root=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BatteryLimit'
. "$PSScriptRoot\Stop-Trays.ps1"
foreach ($task in Get-ScheduledTask -TaskPath '\') {
    if ($task.TaskName -in 'BatteryLimitTray','BatteryLimitApply') {
        Unregister-ScheduledTask -InputObject $task -Confirm:$false
    }
}
Stop-BatteryTrays $root
if (Test-Path -LiteralPath $root) {
    if ((Get-Item -LiteralPath $root).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected link in application path.' }
    foreach ($name in 'BatteryLimit.ps1','Core.ps1','Tray.ps1') {
        $file=Join-Path $root $name
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
    }
}
Write-Host 'Removed tasks and installed scripts. Firmware state and saved data are unchanged.'
Read-Host 'Press Enter to close'
