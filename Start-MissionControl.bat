@echo off
setlocal
set "SCRIPT=%~dp0Start-MissionControl.ps1"
if not exist "%SCRIPT%" (
    echo Mission Control launcher not found: "%SCRIPT%"
    exit /b 1
)
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
exit /b %ERRORLEVEL%
