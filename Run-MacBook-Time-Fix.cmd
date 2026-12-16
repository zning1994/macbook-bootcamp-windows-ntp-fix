@echo off
cd /d "%~dp0"
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-MacBook-Windows-Time.ps1" -Mode Repair
if errorlevel 1 (
    echo.
    echo PowerShell returned an error. Review C:\ProgramData\MacBookTimeFix\MacBookTimeFix.log
    pause
)
