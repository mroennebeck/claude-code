@echo off
rem Entfernt das Claude-Limits-Widget wieder.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Deinstallieren
echo.
pause
