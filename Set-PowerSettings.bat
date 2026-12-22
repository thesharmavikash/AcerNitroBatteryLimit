@echo off
title Configure Power Settings
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Set-PowerSettings.ps1" -Interactive
pause

