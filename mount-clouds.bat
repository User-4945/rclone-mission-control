@echo off
setlocal

set "ROOT=%~dp0"
set "SCRIPT=%ROOT%mount-clouds.ps1"

if not exist "%SCRIPT%" (
    echo Mount script not found: "%SCRIPT%"
    exit /b 1
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
exit /b %ERRORLEVEL%
