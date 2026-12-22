$ErrorActionPreference = 'Stop'

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

$root=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BatteryLimit'
if ($root -eq $PSScriptRoot) { throw 'Install from the source directory.' }
$null=[IO.Directory]::CreateDirectory($root)
function Assert-Protected($Path) {
    $item=Get-Item -LiteralPath $Path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link at $Path" }
    $acl=Get-Acl -LiteralPath $Path
    $admins='S-1-5-32-544','S-1-5-18','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464',$id.User.Value
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $admins) { throw "Unexpected owner at $Path" }
    foreach ($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $admins -and
            ($rule.FileSystemRights -band 0xD0156) -and !($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly)) {
            throw "Unsafe write permissions at $Path"
        }
    }
}
Assert-Protected $root
$data=Join-Path $root Data
$null=[IO.Directory]::CreateDirectory($data)
Assert-Protected $data
foreach ($file in Get-ChildItem -LiteralPath $data -Force) { Assert-Protected $file.FullName }
foreach ($name in 'Core.ps1','Tray.ps1','BatteryLimit.ps1') {
    $dest=Join-Path $root $name
    if (Test-Path -LiteralPath $dest) { Assert-Protected $dest }
    [IO.File]::WriteAllBytes($dest,[IO.File]::ReadAllBytes((Join-Path $PSScriptRoot $name)))
    Assert-Protected $dest
}
. (Join-Path $root 'Core.ps1')
if (!(Test-Path -LiteralPath $SettingsPath)) {
    foreach ($legacy in "$PSScriptRoot\Data\settings.json","$PSScriptRoot\settings.json") {
        if (Test-Path -LiteralPath $legacy) { Write-AtomicJson $SettingsPath (Read-Preference $legacy); break }
    }
}
$oldAlerts=Join-Path $PSScriptRoot 'Data\alerts.json'
$newAlerts=Join-Path $data 'alerts.json'
if ((Test-Path -LiteralPath $oldAlerts) -and !(Test-Path -LiteralPath $newAlerts)) {
    [IO.File]::WriteAllBytes($newAlerts,[IO.File]::ReadAllBytes($oldAlerts))
}
$entry = Join-Path $root 'BatteryLimit.ps1'
$exe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"

$user   = "$env:USERDOMAIN\$env:USERNAME"

$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
$settings.ExecutionTimeLimit = 'PT0S'   # no time limit

# Tray at logon
$action = New-ScheduledTaskAction -Execute $exe -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$entry`" -Mode tray"
$trigger   = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
Register-ScheduledTask -TaskName 'BatteryLimitTray' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null

# Apply at startup as SYSTEM
$action2    = New-ScheduledTaskAction -Execute $exe -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$entry`" -Mode apply"
$trigger2   = New-ScheduledTaskTrigger -AtStartup
$principal2 = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName 'BatteryLimitApply' -Action $action2 -Trigger $trigger2 -Principal $principal2 -Settings $settings -Force | Out-Null

. "$PSScriptRoot\Stop-Trays.ps1"
Stop-BatteryTrays $root
Start-ScheduledTask -TaskName 'BatteryLimitTray'
Write-Host 'Installed. Tray icon is starting. Tasks: BatteryLimitTray, BatteryLimitApply.'
Read-Host 'Press Enter to close'




