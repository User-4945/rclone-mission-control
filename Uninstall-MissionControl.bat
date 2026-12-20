@echo off
setlocal

set "ROOT=%~dp0"
set "SCRIPT=%ROOT%Uninstall-MissionControl.ps1"

if not exist "%SCRIPT%" (
    echo Mission Control uninstaller not found: "%SCRIPT%"
    exit /b 1
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
exit /b %ERRORLEVEL%
