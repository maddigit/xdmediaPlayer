@echo off
setlocal
cd /d "%~dp0"
echo ===== mmpegxd runner =====
echo This will run mmpeg.ps1 via Windows PowerShell and keep the window open.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0mmpeg.ps1"
echo.
echo ExitCode=%ERRORLEVEL%
pause

