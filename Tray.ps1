function Set-TrayIcon([int]$Percent, [bool]$LimitOn) {
    # 16x16 battery glyph: fill = charge level, green = limit on, orange = off, red = low.
    $bmp = New-Object System.Drawing.Bitmap 16, 16
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::Transparent)
    $outline = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(230, 230, 230))
    $color = [System.Drawing.Color]::Orange
    if ($LimitOn) { $color = [System.Drawing.Color]::LimeGreen }
    if ($Percent -eq -1) { $color = [System.Drawing.Color]::Gray } elseif ($Percent -lt 20) { $color = [System.Drawing.Color]::Red }
    $fill = New-Object System.Drawing.SolidBrush $color
    $w = [int][Math]::Round(10 * [Math]::Max(0, [Math]::Min(100, $Percent)) / 100)
    if ($w -gt 0) { $g.FillRectangle($fill, 2, 5, $w, 6) }
    $g.DrawRectangle($outline, 1, 4, 11, 7)
    $g.FillRectangle($outline.Brush, 13, 6, 2, 4)
    $g.Dispose(); $fill.Dispose(); $outline.Dispose()

    $h = $bmp.GetHicon()
    $script:icon.Icon = [System.Drawing.Icon]::FromHandle($h)
    if ($script:iconHandle -ne [IntPtr]::Zero) { [void][Native.Icon]::DestroyIcon($script:iconHandle) }
    $script:iconHandle = $h
    $bmp.Dispose()
}



function Show-Notice($Message) {
    $script:icon.ShowBalloonTip(5000,'BatteryLimit',$Message,[Windows.Forms.ToolTipIcon]::Info)
}

function Request-Refresh($Action='sample') {
    if ($script:job) {
        if ($Action -ne 'sample' -and ($Action -ne 'apply' -or !$script:pending)) { $script:pending=$Action }
        return
    }
    $script:worker.Commands.Clear()
    $null=$script:worker.AddScript({
        param($Action)
        $b=Get-BatteryInfo
        $now=[datetime]::UtcNow
        if ($Action -ne 'sample' -or $now -ge $script:nextCheck -or $b.Source -ne $script:source) {
            if ($Action -eq 'sample') { $Action='apply' }
            $script:state=Invoke-LockedControl $Action
            if ($script:source -and $script:source -ne $b.Source) { Write-Log "Power changed to $($b.Source)" }
            $script:source=$b.Source
            $script:nextCheck=$now.AddMinutes(5)
            if ($script:state.TravelUntil -gt [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) {
                $end=[DateTimeOffset]::FromUnixTimeSeconds($script:state.TravelUntil).UtcDateTime
                if ($end -lt $script:nextCheck) { $script:nextCheck=$end }
            }
        }
        $t=Get-Telemetry $b
        if ($script:day -ne $now.ToLocalTime().Date -and $now -ge $script:nextHealth) {
            $script:nextHealth=$now.AddHours(1)
            $h=Get-Health
            if ($h) { Save-Health $h; $script:day=$now.ToLocalTime().Date }
        }
        [pscustomobject]@{Battery=$b; State=$script:state; Metrics=$t}
    }.ToString()).AddArgument($Action)
    $script:job=$script:worker.BeginInvoke()
    $script:timer.Interval=200
}

function Update-Display($Result) {
    $b=$Result.Battery
    $st=$Result.State
    $pct=if ($b.Percent -ge 0) { "$($b.Percent)%" } else { 'unknown' }
    $lim=if ($st.Enabled) {'80%'} else {'100%'}
    $script:miLimit.Checked=$st.Enabled
    $script:miLimit.Enabled=$true
    $script:miStatus.Text="$pct ($($b.Source)) - $($Result.Metrics.Power) $($Result.Metrics.Runtime)"
    $script:travel.Text='Travel - charge to 100% for two hours'
    if ($st.TravelUntil -gt [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) {
        $script:travel.Text='Travel until ' + [DateTimeOffset]::FromUnixTimeSeconds($st.TravelUntil).LocalDateTime.ToString('HH:mm') + ' (restart)'
    }
    $text="$pct $($b.Source) - cap $lim - $($Result.Metrics.Power)"
    $script:icon.Text=$text.Substring(0,[math]::Min(63,$text.Length))
    $key="$pct/$lim"
    if ($key -ne $script:iconKey) {
        $old=$script:icon.Icon
        Set-TrayIcon $b.Percent $st.Enabled
        if ($old -and $script:iconKey) { $old.Dispose() }
        $script:iconKey=$key
    }
    $alert=Get-ChargeAlert $script:alerts $b $st.Enabled
    if ($alert -and $alert -ne $script:alert) { Show-Notice "$alert ($pct)" }
    $script:alert=$alert
}

function Receive-Refresh {
    if (!$script:job) { if ($script:failures) { Request-Refresh apply } else { Request-Refresh }; return }
    if (!$script:job.IsCompleted) { return }
    try {
        $result=$script:worker.EndInvoke($script:job)
        if ($script:worker.Streams.Error.Count) { throw $script:worker.Streams.Error[0] }
        Update-Display $result[0]
        $script:failures=0
        $script:timer.Interval=60000
    } catch {
        $script:failures++
        $script:miStatus.Text='Refresh failed - retrying'
        $script:miLimit.Enabled=$false
        $script:icon.Text='BatteryLimit - status unavailable'
        if ($script:failures -eq 1) { Show-Notice $_.Exception.Message }
        Write-Log "Refresh failed: $($_.Exception.Message)"
        $script:timer.Interval=[int][math]::Min(300000.0,5000*[math]::Pow(2,[math]::Min(6,$script:failures-1)))
        $script:worker.Streams.Error.Clear()
    } finally { $script:job=$null }
    if ($script:pending) { $a=$script:pending; $script:pending=$null; Request-Refresh $a }
}

function Initialize-TrayWorker($Worker) {
    if ($script:EmbeddedCore) {
        $null=$Worker.AddScript('$Mode="tray"' + [Environment]::NewLine + $script:EmbeddedCore + [Environment]::NewLine + '$script:nextCheck=[datetime]::MinValue').Invoke()
    } else {
        $null=$Worker.AddScript('param($core) $Mode="tray"; . $core; $script:nextCheck=[datetime]::MinValue').AddArgument((Join-Path $PSScriptRoot 'Core.ps1')).Invoke()
    }
}

function Start-Tray {
    $created=$false
    $mutex=[Threading.Mutex]::new($true,'Local\BatteryLimitTray',[ref]$created)
    if (!$created) { $mutex.Dispose(); return }
    Add-Type -AssemblyName System.Windows.Forms,System.Drawing
    Add-Type -Namespace Native -Name Icon -MemberDefinition '[DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);'
    $script:iconHandle=[IntPtr]::Zero
    $script:icon=[Windows.Forms.NotifyIcon]::new()
    $menu=[Windows.Forms.ContextMenuStrip]::new()
    $script:miStatus=$menu.Items.Add('Checking battery...')
    $script:miStatus.Enabled=$false
    $script:miLimit=$menu.Items.Add('Battery Care - limit to 80%')
    $script:miLimit.Enabled=$false
    $script:miLimit.add_Click({ if ($script:miLimit.Checked) { Request-Refresh off } else { Request-Refresh on } })
    $script:travel=$menu.Items.Add('Travel - charge to 100% for two hours')
    $script:travel.add_Click({Request-Refresh travel})
    $menu.Items.Add('Percentage alerts...').add_Click({Edit-Alerts})
    $menu.Items.Add('Re-apply now').add_Click({Request-Refresh apply})
    $menu.Items.Add('Open log').add_Click({Start-Process "$env:SystemRoot\System32\notepad.exe" -ArgumentList "`"$LogPath`""})
    $menu.Items.Add('Exit').add_Click({[Windows.Forms.Application]::Exit()})
    $script:icon.ContextMenuStrip=$menu
    $script:icon.Icon=[Drawing.SystemIcons]::Information
    $script:icon.Visible=$true
    try { $script:alerts=Read-Alerts }
    catch {
        $script:alerts=[pscustomobject]@{Source='Both';AC=0;DC=20}
        Show-Notice $_.Exception.Message
    }
    $script:worker=[PowerShell]::Create()
    Initialize-TrayWorker $script:worker
    if ($script:worker.HadErrors) { throw $script:worker.Streams.Error[0] }
    $script:timer=[Windows.Forms.Timer]::new()
    $script:timer.add_Tick({Receive-Refresh})
    $sync=[Windows.Forms.Control]::new()
    $null=$sync.Handle
    $watch=[IO.FileSystemWatcher]::new($DataDir,'settings.json')
    $watch.SynchronizingObject=$sync
    $watch.add_Changed({Request-Refresh apply})
    $watch.add_Created({Request-Refresh apply})
    $watch.add_Deleted({Request-Refresh apply})
    $watch.add_Renamed({Request-Refresh apply})
    $watch.EnableRaisingEvents=$true
    $handler=[Microsoft.Win32.PowerModeChangedEventHandler]{
        param($sender,$e)
        if ($e.Mode -ne 'Suspend') { $null=$sync.BeginInvoke([Action]{Request-Refresh apply}) }
    }
    [Microsoft.Win32.SystemEvents]::add_PowerModeChanged($handler)
    try {
        Write-Log 'tray started'
        Request-Refresh apply
        $script:timer.Start()
        [Windows.Forms.Application]::Run()
    } finally {
        [Microsoft.Win32.SystemEvents]::remove_PowerModeChanged($handler)
        $watch.Dispose()
        $script:timer.Dispose()
        $sync.Dispose()
        $script:worker.Dispose()
        $script:icon.Visible=$false
        $script:icon.Dispose()
        $menu.Dispose()
        if ($script:iconHandle -ne [IntPtr]::Zero) { [void][Native.Icon]::DestroyIcon($script:iconHandle) }
        $mutex.ReleaseMutex()
        $mutex.Dispose()
        Write-Log 'tray stopped'
    }
}






function Read-Alerts {
    $path=Join-Path $DataDir 'alerts.json'
    if (!(Test-Path -LiteralPath $path)) { return [pscustomobject]@{Source='Both'; AC=0; DC=20} }
    $a=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($a.Source -notin 'AC','DC','Both','Off' -or $a.AC -isnot [int] -and $a.AC -isnot [long] -or
        $a.DC -isnot [int] -and $a.DC -isnot [long] -or $a.AC -lt 0 -or $a.AC -gt 100 -or $a.DC -lt 1 -or $a.DC -gt 100) {
        throw 'Invalid alerts.json. Save new alert settings to repair it.'
    }
    $a
}

function Get-ChargeAlert($Config,$Battery,$Limited) {
    if ($Battery.Percent -lt 0 -or $Battery.Percent -gt 100) { return }
    if ($Battery.Source -eq 'battery' -and $Config.Source -in 'DC','Both' -and $Battery.Percent -le $Config.DC) {
        return "Battery at or below $($Config.DC)%"
    }
    if ($Battery.Source -eq 'AC' -and $Config.Source -in 'AC','Both') {
        $target=if ($Config.AC) { $Config.AC } elseif ($Limited) {80} else {100}
        if ($Battery.Percent -ge $target) { return "Plugged in at or above $target%" }
    }
}

function Edit-Alerts {
    $form=[Windows.Forms.Form]::new()
    try {
        $form.Text='Battery percentage alerts'
        $form.ClientSize=[Drawing.Size]::new(395,260)
        $form.StartPosition='CenterScreen'
        $form.FormBorderStyle='FixedDialog'
        $form.MaximizeBox=$false
        $form.MinimizeBox=$false
        $form.TopMost=$true
        $form.Font=[Drawing.Font]::new('Segoe UI',10)
        $labels='Notify when using','AC - at or above (%)','DC - at or below (%)'
        for ($i=0;$i -lt 3;$i++) {
            $label=[Windows.Forms.Label]::new()
            $label.Text=$labels[$i]
            $label.SetBounds(18,(20+40*$i),185,28)
            $form.Controls.Add($label)
        }
        $source=[Windows.Forms.ComboBox]::new()
        $source.DropDownStyle='DropDownList'
        $source.Items.AddRange([object[]]@('AC','DC','Both','Off'))
        $source.SelectedItem=[string]$script:alerts.Source
        $source.SetBounds(214,16,158,28)
        $ac=[Windows.Forms.NumericUpDown]::new()
        $ac.SetBounds(214,56,158,28)
        $ac.Value=$script:alerts.AC
        $dc=[Windows.Forms.NumericUpDown]::new()
        $dc.SetBounds(214,96,158,28)
        $dc.Minimum=1
        $dc.Value=$script:alerts.DC
        $syncFields={
            $ac.Enabled=$source.SelectedItem -in 'Both','AC'
            $dc.Enabled=$source.SelectedItem -in 'Both','DC'
        }
        $source.add_SelectedIndexChanged($syncFields)
        & $syncFields
        $note=[Windows.Forms.Label]::new()
        $note.Text="AC is plugged in. DC is battery power.`r`nAC 0 follows the 80% or 100% target. Alerts do not change charging or switch power sources."
        $note.SetBounds(18,135,360,72)
        $save=[Windows.Forms.Button]::new()
        $save.Text='Save'
        $save.DialogResult='OK'
        $save.SetBounds(175,213,94,32)
        $cancel=[Windows.Forms.Button]::new()
        $cancel.Text='Cancel'
        $cancel.DialogResult='Cancel'
        $cancel.SetBounds(278,213,94,32)
        $form.Controls.AddRange([Windows.Forms.Control[]]@($source,$ac,$dc,$note,$save,$cancel))
        $form.AcceptButton=$save
        $form.CancelButton=$cancel
        if ($form.ShowDialog() -eq 'OK') {
            $new=[pscustomobject]@{Source=[string]$source.SelectedItem;AC=[int]$ac.Value;DC=[int]$dc.Value}
            Write-AtomicJson (Join-Path $DataDir 'alerts.json') $new
            $script:alerts=$new
            $script:alert=$null
            Request-Refresh
        }
    } catch { Show-Notice $_.Exception.Message }
    finally { $form.Dispose() }
}


