$ErrorActionPreference='Stop'
. "$PSScriptRoot\Core.ps1"
. "$PSScriptRoot\Tray.ps1"
function Assert-True($Condition,$Label) {
    if (!$Condition) { throw "FAILED $Label" }
    "PASS $Label"
}
function Assert-Throws($Action,$Label) {
    $failed=$false
    try { &$Action | Out-Null } catch { $failed=$true }
    Assert-True $failed $Label
}
foreach ($f in Get-ChildItem $PSScriptRoot -Recurse -Filter *.ps1) {
    $errors=$null
    $null=[Management.Automation.Language.Parser]::ParseFile($f.FullName,[ref]$null,[ref]$errors)
    if ($errors) { throw "$f $errors" }
}
$DataDir=Join-Path $env:TEMP ([guid]::NewGuid().ToString())
$null=[IO.Directory]::CreateDirectory($DataDir)
$SettingsPath=Join-Path $DataDir 'settings.json'
$script:enabled=$true
$script:reads=0
$script:writes=0
function Get-LimitState { $script:reads++; [pscustomobject]@{Enabled=$script:enabled;Supported=$true} }
function Set-Limit($On) { $script:writes++; if (!$script:ignore) { $script:enabled=$On } }
function Get-Metric($Class) { [pscustomobject]@{RemainingCapacity=30000;DischargeRate=15000;Voltage=11000} }
try {
    $null=Invoke-LockedControl apply
    Assert-True ($reads -eq 1 -and !$writes) 'one firmware read when unchanged'
    $null=Invoke-LockedControl off
    Assert-True (!$enabled -and !(Get-Settings).limit) 'persistent off'
    $null=Invoke-LockedControl travel
    $s=Get-Settings
    Assert-True (!(Get-Wanted $s ($s.travelUntil-1)) -and (Get-Wanted $s $s.travelUntil)) 'travel expiry'
    Assert-True (Test-Path "$SettingsPath.bak") 'backup on replacement'
    $script:ignore=$true
    Assert-Throws {Invoke-LockedControl on} 'unconfirmed firmware change'
    Assert-True ((Get-Settings).travelUntil -eq $s.travelUntil) 'failed write preserves preferences'
    $script:ignore=$false
    Write-AtomicJson $SettingsPath @{limit='false'}
    $script:cached=$null
    Assert-Throws {Invoke-LockedControl apply} 'invalid setting rejected'
    $null=Invoke-LockedControl on
    Assert-True $enabled 'explicit selection repairs preferences'
    $health=[pscustomobject]@{Day='2026-01-01';HealthPct=92}
    Save-Health $health
    Save-Health $health
    Assert-True (@(Import-Csv "$DataDir\history.csv").Count -eq 1) 'daily deduplication'
    Assert-True ((Get-Telemetry @{Source='battery'}).Runtime -match '120') 'runtime estimate'
    $script:worker=[PowerShell]::Create()
    $script:timer=@{Interval=0}
    $null=$worker.AddScript('param($core) $Mode="tray"; . $core; $script:nextCheck=[datetime]::MinValue').AddArgument((Join-Path $PSScriptRoot 'Core.ps1')).Invoke()
    $worker.Commands.Clear()
    $native=$worker.AddScript('Get-BatteryInfo').Invoke()
    Assert-True ($native.Count -eq 1 -and $native[0].Source -in 'AC','battery','unknown') 'native power status inside worker'
    $worker.Commands.Clear()
    $null=$worker.AddScript({
        $ErrorActionPreference='Stop'
        $script:nextCheck=[datetime]::MinValue
        $script:count=0
        function Get-BatteryInfo { @{Source='AC';Percent=75} }
        function Invoke-LockedControl($action) { $script:count++; @{TravelUntil=0;Count=$script:count} }
        function Get-Telemetry { @{Power='Idle'} }
        function Get-Health {}
    }.ToString()).Invoke()
    foreach ($i in 1..60) {
        Request-Refresh
        $r=$worker.EndInvoke($script:job)
        $script:job=$null
        if ($worker.HadErrors) { throw $worker.Streams.Error[0] }
    }
    Assert-True ($r[0].State.Count -eq 1) 'background worker reuses firmware snapshot'
    Request-Refresh apply
    $r=$worker.EndInvoke($script:job)
    Assert-True ($r[0].State.Count -eq 2) 'immediate event refresh'
    $script:miLimit=@{}
    $script:miStatus=@{}
    $script:travel=@{}
    $script:icon=@{}
    $script:draws=0
    function Set-TrayIcon { $script:draws++ }
    function Show-Notice {}
    1..60 | ForEach-Object { Update-Display $r[0] }
    Assert-True ($draws -eq 1) 'one icon render for stable samples'
    $script:ignore=$false
    $script:enabled=$true
    $savedPath=$SettingsPath
    $SettingsPath=Join-Path $DataDir 'missing\settings.json'
    Assert-Throws { Invoke-LockedControl off } 'unwritable preferences rejected'
    Assert-True $script:enabled 'firmware rollback after storage failure'
    $SettingsPath=$savedPath
    $cfg=Read-Alerts
    Assert-True ((Get-ChargeAlert $cfg @{Source='AC';Percent=80} $true) -and !(Get-ChargeAlert $cfg @{Source='AC';Percent=80} $false)) 'default alert follows cap'
    $cfg.AC=72
    $cfg.DC=25
    $cfg.Source='DC'
    Write-AtomicJson "$DataDir\alerts.json" $cfg
    $cfg=Read-Alerts
    Assert-True ((Get-ChargeAlert $cfg @{Source='battery';Percent=25} $true) -and !(Get-ChargeAlert $cfg @{Source='AC';Percent=95} $true)) 'DC only after reload'
    $cfg.Source='AC'
    Assert-True ((Get-ChargeAlert $cfg @{Source='AC';Percent=72} $false) -and !(Get-ChargeAlert $cfg @{Source='battery';Percent=10} $false)) 'AC only'
    $cfg.Source='Both'
    Assert-True (!(Get-ChargeAlert $cfg @{Source='AC';Percent=71} $false) -and !(Get-ChargeAlert $cfg @{Source='battery';Percent=-1} $true)) 'below target and missing data'
    $cfg.Source='Off'
    Assert-True (!(Get-ChargeAlert $cfg @{Source='battery';Percent=20} $false)) 'disabled alerts'
    $cfg.DC=101
    Write-AtomicJson "$DataDir\alerts.json" $cfg
    Assert-Throws {Read-Alerts} 'invalid threshold'
    $powerCode=Get-Content "$PSScriptRoot\Set-PowerSettings.ps1" -Raw
    if (!$powerCode.Contains('& powercfg.exe @Arguments')) { throw 'Update the powercfg mock first' }
    $mocked=[scriptblock]::Create($powerCode.Replace('& powercfg.exe @Arguments','Invoke-FakePower @Arguments').Replace('if ($LASTEXITCODE -ne 0)','if ($false)'))
    function Invoke-FakePower {
        switch ($args[0]) {
            '/getactivescheme' { '00000000-0000-0000-0000-000000000001' }
            '/qh' { '0x{0:X8} 0x{1:X8}' -f $plan.AC[$args[3]],$plan.DC[$args[3]] }
            '/setacvalueindex' { $plan.AC[$args[3]]=[int]$args[4] }
            '/setdcvalueindex' { $plan.DC[$args[3]]=[int]$args[4] }
            '/setactive' {}
            default {throw 'Unexpected powercfg call'}
        }
    }
    foreach ($scope in 'AC','DC','Both') {
        $plan=@{AC=@{VIDEOIDLE=10;VIDEODIM=20;STANDBYIDLE=30;LIDACTION=2}; DC=@{VIDEOIDLE=40;VIDEODIM=50;STANDBYIDLE=60;LIDACTION=3}}
        $backupFile="$DataDir\$scope.json"
        &$mocked -Source $scope -TimersOnly -ScreenMinutes 5 -SleepMinutes 8 -SleepMinutesDC 6 -BackupPath $backupFile 6>$null
        $expectedAC=if ($scope -eq 'DC') {'10,20,30,2'} else {'300,300,480,2'}
        $expectedDC=if ($scope -eq 'AC') {'40,50,60,3'} else {'300,300,360,3'}
        $fields='VIDEOIDLE','VIDEODIM','STANDBYIDLE','LIDACTION'
        Assert-True (($plan.AC[$fields] -join ',') -eq $expectedAC -and ($plan.DC[$fields] -join ',') -eq $expectedDC) "$scope timers preserve other settings"
        &$mocked -Source $scope -TimersOnly -Restore -BackupPath $backupFile 6>$null
        Assert-True (($plan.AC[$fields] -join ',') -eq '10,20,30,2' -and ($plan.DC[$fields] -join ',') -eq '40,50,60,3') "$scope timer restore"
    }

    $code=Get-Content "$PSScriptRoot\Updates.ps1" -Raw
    $restore=$code.Substring($code.IndexOf('function Restore-UpdateState'))
    . ([scriptblock]::Create($restore.Substring(0,$restore.IndexOf('try {'))))
    Assert-Throws {Restore-UpdateState @(@{name='legacy'})} 'legacy backup cannot silently overwrite service settings'
    $policies=@(@{name='NoAutoUpdate'})
    Assert-Throws {Restore-UpdateState ([pscustomobject]@{version=2; policies=[pscustomobject]@{}})} 'missing policy detected before changes'
} finally {
    if ($script:worker) { $script:worker.Dispose() }
    foreach ($file in Get-ChildItem -LiteralPath $DataDir -File) { Remove-Item -LiteralPath $file.FullName }
    Remove-Item -LiteralPath $DataDir
}




