<#
.SYNOPSIS
    Block or allow Windows Update. Save settings before changes.

.DESCRIPTION
    block  Policy: no automatic updates and no Update access; disables the update
           services (wuauserv, UsoSvc, WaaSMedicSvc, BITS-not-touched) and the
           update scheduled tasks. Remembers which tasks were enabled.
    allow  Undo everything block did and restore saved service start types.
    status Show the current state.

    Needs administrator rights; the script self-elevates.
#>
param([ValidateSet('block', 'allow', 'status', 'legacy-recovery')][string]$Mode = 'status')

$ErrorActionPreference = 'Stop'
$StatePath = Join-Path $PSScriptRoot 'updates-state.json'
$PolicyWU  = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
$PolicyAU  = "$PolicyWU\AU"
$Services  = @{ wuauserv = 3; UsoSvc = 3; WaaSMedicSvc = 3 }    # name = default start (3 = manual)
$TaskPaths = '\Microsoft\Windows\UpdateOrchestrator\', '\Microsoft\Windows\WindowsUpdate\', '\Microsoft\Windows\WaaSMedic\'

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Mode $Mode"
    exit
}

function Set-ServiceStart([string]$Name, [int]$Start) {
    # WaaSMedicSvc is protected: sc.exe is refused, so write the registry value directly.
    $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    if (-not (Test-Path $key)) { return }
    try { Set-ItemProperty -Path $key -Name Start -Value $Start -ErrorAction Stop }
    catch { throw "  $Name : registry write refused ($($_.Exception.Message.Split("`n")[0]))" }
}

function Show-State {
    Write-Host "`n--- Windows Update state ---"
    $na = (Get-ItemProperty $PolicyAU -ErrorAction SilentlyContinue).NoAutoUpdate
    $dis = (Get-ItemProperty $PolicyWU -ErrorAction SilentlyContinue).DisableWindowsUpdateAccess
    "Policy NoAutoUpdate            : $(if ($na -eq 1) { 'blocked' } else { 'default' })"
    "Policy DisableWindowsUpdateAccess: $(if ($dis -eq 1) { 'blocked' } else { 'default' })"
    foreach ($s in $Services.Keys) {
        $start = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$s" -ErrorAction SilentlyContinue).Start
        $name = switch ($start) { 2 { 'automatic' } 3 { 'manual' } 4 { 'DISABLED' } default { "$start" } }
        $state = (Get-Service $s -ErrorAction SilentlyContinue).Status
        "Service {0,-13}: {1} ({2})" -f $s, $name, $state
    }
    $enabled = 0; $total = 0
    foreach ($p in $TaskPaths) { Get-ScheduledTask -TaskPath "$p*" -ErrorAction SilentlyContinue | ForEach-Object { $total++; if ($_.State -ne 'Disabled') { $enabled++ } } }
    "Update tasks enabled          : $enabled of $total"
}



$policies=@(
    @{key=$PolicyAU;name='NoAutoUpdate'}
    @{key=$PolicyAU;name='AUOptions'}
    @{key=$PolicyWU;name='DisableWindowsUpdateAccess'}
)
function Read-Policy($item) {
    if (Test-Path -LiteralPath $item.key) {
        $key=Get-Item -LiteralPath $item.key
        if ($item.name -in $key.GetValueNames()) {
            if ($key.GetValueKind($item.name) -ne 'DWord') { throw 'Unexpected policy type.' }
            return $key.GetValue($item.name)
        }
    }
}
function Save-UpdateState {
    if (Test-Path -LiteralPath $StatePath) { throw 'Backup already exists. Resolve the previous block before continuing.' }
    $saved=@{
        version=2
        policies=@{}
        services=@{}
        tasks=@()
    }
    foreach ($item in $policies) { $saved.policies[$item.name]=Read-Policy $item }
    foreach ($s in $Services.Keys) {
        $key="HKLM:\SYSTEM\CurrentControlSet\Services\$s"
        if (Test-Path -LiteralPath $key) {
            $saved.services[$s]=@{start=(Get-ItemProperty $key).Start; running=((Get-Service $s).Status -eq 'Running')}
        }
    }
    foreach ($p in $TaskPaths) {
        foreach ($t in (Get-ScheduledTask -TaskPath "$p*" -ErrorAction Stop)) {
            if ($t.State -ne 'Disabled') { $saved.tasks+=@{path=$t.TaskPath;name=$t.TaskName} }
        }
    }
    $stream=[IO.File]::Open($StatePath,'CreateNew','Write','None')
    try {
        $bytes=[Text.Encoding]::UTF8.GetBytes(($saved | ConvertTo-Json -Depth 6))
        $stream.Write($bytes,0,$bytes.Length)
    } finally { $stream.Dispose() }
}
function Restore-UpdateState($saved) {
    if ($saved.version -ne 2) {
        throw 'Legacy backup contains task names only. Original policies and service values are unknown. Backup retained. See README for recovery.'
    }
    foreach ($item in $policies) {
        $name=$item.name
        if (!$saved.policies.PSObject.Properties[$name]) { throw 'Incomplete policy backup.' }
    }
    if (!$saved.services -or $null -eq $saved.tasks) { throw 'Incomplete service or task backup.' }
    foreach ($t in $saved.tasks) {
        if ($t.path -notin $TaskPaths -or !$t.name -or [Management.Automation.WildcardPattern]::ContainsWildcardCharacters($t.name)) { throw 'Unexpected task in backup.' }
    }
    foreach ($item in $policies) {
        $name=$item.name
        $value=$saved.policies.$name
        if ($null -eq $value) {
            if ($null -ne (Read-Policy $item)) { Remove-ItemProperty -LiteralPath $item.key -Name $name }
        } else {
            if (!(Test-Path $item.key)) { New-Item $item.key -Force | Out-Null }
            Set-ItemProperty -LiteralPath $item.key -Name $name -Value $value -Type DWord
        }
        if ((Read-Policy $item) -ne $value) { throw "Cannot verify $name" }
    }
    foreach ($s in $Services.Keys) {
        $prior=$saved.services.$s
        if (!$prior) { continue }
        if ($prior.start -notin 2,3,4) { throw "Invalid start type for $s" }
        Set-ServiceStart $s $prior.start
        if ((Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$s").Start -ne $prior.start) { throw "Cannot verify $s" }
        if ($prior.running -and (Get-Service $s).Status -ne 'Running') { Start-Service $s }
    }
    foreach ($t in $saved.tasks) {
        Enable-ScheduledTask -TaskPath $t.path -TaskName $t.name | Out-Null
        if ((Get-ScheduledTask -TaskPath $t.path -TaskName $t.name).State -eq 'Disabled') { throw "Cannot restore $($t.name)" }
    }
    Move-Item -LiteralPath $StatePath -Destination "$StatePath.$([guid]::NewGuid()).restored"
}

try {
    switch ($Mode) {
        'block' {
            Save-UpdateState
            $saved=Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if (!(Test-Path $PolicyAU)) { New-Item -Path $PolicyAU -Force | Out-Null }
            foreach ($item in $policies) { Set-ItemProperty -Path $item.key -Name $item.name -Value 1 -Type DWord }
            foreach ($s in $Services.Keys) {
                if ($saved.services.$s) { Stop-Service $s -Force; Set-ServiceStart $s 4 }
            }
            foreach ($t in $saved.tasks) { Disable-ScheduledTask -TaskPath $t.path -TaskName $t.name | Out-Null }
        }
        'legacy-recovery' {
            $old=@(Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json)
            if (!$old.Count -or $old[0].version -or !$old[0].name) { throw 'Expected a legacy task list.' }
            Write-Warning 'Original values are unknown. This clears the three update policies, sets the three services to Manual and enables saved tasks.'
            if ((Read-Host 'Type RECOVER to proceed') -ne 'RECOVER') { return }
            $fallback=@{version=2; tasks=$old; policies=[pscustomobject]@{NoAutoUpdate=$null;AUOptions=$null;DisableWindowsUpdateAccess=$null}; services=@{}}
            foreach ($s in $Services.Keys) {
                if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\$s") {
                    $fallback.services[$s]=@{start=3;running=($s -eq 'wuauserv')}
                }
            }
            Restore-UpdateState $fallback
        }
        'allow' {
            Restore-UpdateState (Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json)
        }
    }
    Show-State
} catch {
    Write-Warning $_.Exception.Message
    Write-Warning 'Changes may be partial. Any existing recovery file has been retained.'
    throw
} finally { $null=Read-Host 'Press Enter to close' }


