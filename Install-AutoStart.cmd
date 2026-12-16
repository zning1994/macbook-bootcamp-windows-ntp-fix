@echo off
cd /d "%~dp0"
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-MacBook-Windows-Time.ps1" -Mode Install
if errorlevel 1 pause
