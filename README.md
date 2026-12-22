# BatteryLimit

A Windows tray utility for Acer laptops that support the BatteryControl firmware interface. Keep the battery capped at **80%** for desk use, switch to normal charging, or temporarily charge to full before a trip.

| Mode | Charging behavior |
| --- | --- |
| Battery Care | Enables the firmware's 80% limit |
| Full charge | Allows normal charging until you switch modes |
| Travel | Allows normal charging for two hours, then restores Battery Care at the next check |

## Windows x64 executable

**[Download BatteryLimit.exe](https://github.com/thesharmavikash/AcerNitroBatteryLimit/releases/latest/download/BatteryLimit.exe)** · [SHA-256 checksum](https://github.com/thesharmavikash/AcerNitroBatteryLimit/releases/latest/download/BatteryLimit.exe.sha256) · [Release notes](https://github.com/thesharmavikash/AcerNitroBatteryLimit/releases/latest)

Run `Get-FileHash .\BatteryLimit.exe` in PowerShell and compare the result with the checksum before launching.

The unsigned EXE starts the tray and requests administrator access. It embeds the tray and control scripts and uses Windows PowerShell 5.1 and .NET Framework. It shares the installed app's preferences under Program Files and defaults to the 80% cap on first use. Exit any running tray first. Use the source package below for the compatibility probe, command line or scheduled startup.

GitHub Actions runs tests and builds on Windows when relevant files change on main. Maintainers can also select **Run workflow**. Development artifacts expire after 30 days. Published releases remain available separately.

## Check compatibility first

You need Windows PowerShell 5.1, administrator access and an Acer laptop with the BatteryControl WMI class in `root\wmi`. The reference laptop is an Acer Nitro NL16-71G. Support varies by model and BIOS version. This is an independent project.

1. [Download the ZIP](https://github.com/thesharmavikash/AcerNitroBatteryLimit/archive/refs/heads/main.zip) and extract the entire folder.
2. Review the scripts before granting administrator access. Open **Menu.bat** and select **1** for battery status.
3. Check that the status shows a battery percentage and an enabled or disabled charge limit. If the interface is missing or unsupported, skip installation. Option **9** runs a read-only firmware probe.
4. Use **2** to enable Battery Care or **3** for normal charging. Install only if you want background monitoring and automatic reapplication.

> Custom percentages trigger alerts only. This utility cannot set a 50% cutoff, force discharge or switch the laptop to adapter-only power.

## Install or upgrade

Run **Install.bat** from a trusted copy and approve the Windows administrator prompt. Repeat after changing the code. Existing scheduled tasks keep their original paths until installation runs again.

The installer copies BatteryLimit.ps1, Core.ps1 and Tray.ps1 to Program Files under BatteryLimit. It checks permissions and registers BatteryLimitApply at boot as SYSTEM and BatteryLimitTray at logon for the installing account. It restarts the tray for this source and installation. Exit any older tray launched from a different folder first.

The installed copy uses its Data subfolder for settings, logs, daily history and the control lock. The installer imports existing source preferences only when installed preferences are absent. Old logs and history stay in their original folder. Without installation, scripts use the local Data folder. Menu.bat and the command line use the installed copy when present.

Run **Uninstall.bat** to remove tasks and installed scripts. Saved data and the current firmware setting remain. Select Battery Care first if you want an active Travel session to end before uninstalling.

## Operation

Use **Menu.bat** or right-click the tray icon. Green means the cap is enabled, orange means normal charging, red indicates low charge and gray means the percentage is unknown.

- **Battery Care** enables the 80% cap. A fresh setup defaults to this mode.
- **Full charge** keeps the cap off until you change it.
- **Travel** disables the cap for two hours. The next automatic check after expiry restores Battery Care, even if the previous setting was Full charge. Closing the tray delays restoration until the next apply, startup or tray launch.
- **Re-apply** checks the selected profile immediately.
- **Diagnostics** shows task state, preferences and live readings.
- **Health report** shows a daily capacity sample and monthly averages. It needs firmware capacity data. History starts with the first successful sample.

The tray checks firmware at startup, on resume, on power or settings events and about every five minutes. A silent firmware reset can take that long to detect. It samples Windows power status and optional WMI wattage about once a minute. Runtime uses up to five recent discharge samples. Notifications cover low charge, target reached and refresh errors. Retry intervals increase from five seconds to five minutes.

## Custom alerts and power settings

Right-click the tray icon and choose **Percentage alerts...**. Select AC (plugged in), DC (battery), Both or Off. Set the AC high alert and DC low alert independently. For example, choose Both, AC 75 and DC 25 for a reminder at or above 75% when plugged in and at or below 25% on battery. AC 0 follows the active charge target. The default DC alert is 20%. Save stores the selection in Data\alerts.json, separate from the charging preferences export.

The tray must be running for these notifications. An AC alert above 80% may never trigger with Battery Care enabled. Alerts do not change the firmware cutoff or force the laptop to bypass the battery.

Choose **P** in Menu.bat or run Set-PowerSettings.bat to edit screen and sleep timers for AC, DC or Both. Zero minutes means never. Both applies one display timeout and asks for separate sleep times. The menu leaves lid actions alone. For command-line use, include -TimersOnly to preserve lid actions. Without -Source the script targets both power sources.

    .\Set-PowerSettings.ps1 -TimersOnly -Source AC -ScreenMinutes 30 -SleepMinutes 60
    .\Set-PowerSettings.ps1 -TimersOnly -Source DC -ScreenMinutes 5 -SleepMinutesDC 15
    .\Set-PowerSettings.ps1 -TimersOnly -Source DC -Restore

## Command line

Run in Windows PowerShell from the project folder.

    .\BatteryLimit.ps1 -Mode status
    .\BatteryLimit.ps1 -Mode on
    .\BatteryLimit.ps1 -Mode off
    .\BatteryLimit.ps1 -Mode travel
    .\BatteryLimit.ps1 -Mode apply
    .\BatteryLimit.ps1 -Mode diagnostics
    .\BatteryLimit.ps1 -Mode report
    .\BatteryLimit.ps1 -Mode export -Path C:\Temp\preferences.json
    .\BatteryLimit.ps1 -Mode import -Path C:\Temp\preferences.json

Export to a new file in an existing directory. Imports apply immediately. Travel expiry is absolute. Invalid preferences stop automatic changes. Recover by importing a known good settings.json.bak or explicitly choosing on or off. The backup stores the previous version.

## Separate system utilities

Set-PowerSettings.ps1 changes display, sleep and lid settings. Use -VerifyOnly to check defaults or -Restore to recover the first saved settings for the active plan. Each plan gets its own backup. A matching legacy PowerSettings.backup.json remains usable.

Updates.ps1 is separate from battery management. Blocking updates can delay security patches. Use -Mode status to inspect Windows Update. For new backups, -Mode allow restores recorded policy values, service startup types and previously enabled tasks. Errors can leave partial changes. The recovery file stays available until restoration succeeds.

Older updates-state.json files contain task names only. Exact recovery of the original policies and service values is impossible from those files. Use a known system backup if available. The optional command below prompts before applying the old fallback behavior. It clears the three managed policy values, sets the three affected services to Manual, starts Windows Update and enables the saved tasks. These defaults may differ from your previous settings. Successful recovery archives the original file.

    .\Updates.ps1 -Mode legacy-recovery

## Local files

Menu option 9 replaces the previous firmware transcript in the source folder under Data\battery-probe-result.txt. The transcript can include your Windows username and computer name. Keep Data, power-plan backups and Windows Update recovery files private when sharing the app. Keep the recovery files in place for restore operations.

## Verification

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Tests.ps1
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Set-PowerSettings.ps1 -VerifyOnly

Tests use temporary data, simulated firmware and a read-only Windows power query. After installation, use Diagnostics to check both tasks. Confirm the tray follows plug and unplug events, then check the selected cap after sleep and reboot.
