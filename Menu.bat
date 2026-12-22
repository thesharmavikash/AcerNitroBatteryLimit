@echo off
setlocal
set "APP=%~dp0BatteryLimit.ps1"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
:menu
cls
echo ============ BatteryLimit ============
echo  1  Battery status
echo  2  Battery Care - 80%%
echo  3  Full charge - 100%%
echo  4  Re-apply preferences
echo  5  Start tray
echo  6  Install or upgrade
echo  7  Uninstall
echo  8  Open log
echo  9  Probe firmware
echo  T  Travel - 100%% for two hours
echo  R  Health report
echo  D  Diagnostics
echo  P  Screen and sleep settings - AC, DC or both
echo  0  Exit
choice /c 123456789TRDP0 /n /m "Choose an option "
if errorlevel 14 exit /b
if errorlevel 13 (call "%~dp0Set-PowerSettings.bat"& goto menu)
if errorlevel 12 (set "MODE=diagnostics"& goto run)
if errorlevel 11 (set "MODE=report"& goto run)
if errorlevel 10 (set "MODE=travel"& goto run)
if errorlevel 9 (call "%~dp0tools\probe-battery-functions.bat"& goto menu)
if errorlevel 8 goto log
if errorlevel 7 (call "%~dp0Uninstall.bat"& goto menu)
if errorlevel 6 (call "%~dp0Install.bat"& goto menu)
if errorlevel 5 (call "%~dp0Start-Tray.bat"& goto menu)
if errorlevel 4 (set "MODE=apply"& goto run)
if errorlevel 3 (set "MODE=off"& goto run)
if errorlevel 2 (set "MODE=on"& goto run)
set "MODE=status"
:run
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%APP%" -Mode %MODE% -Pause
goto menu
:log
set "LOG=%~dp0Data\log.txt"
if exist "%ProgramFiles%\BatteryLimit\BatteryLimit.ps1" set "LOG=%ProgramFiles%\BatteryLimit\Data\log.txt"
if exist "%LOG%" (start "" "%SystemRoot%\System32\notepad.exe" "%LOG%") else (echo No log yet.& pause)
goto menu

