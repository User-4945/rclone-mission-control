@echo off
setlocal
set "SCRIPT=%~dp0MissionControlSetup.ps1"
set "INTERACTIVE=1"
if not exist "%SCRIPT%" (
    echo Mission Control setup window was not found: "%SCRIPT%"
    exit /b 1
)
for %%A in (%*) do if /i "%%~A"=="-Automation" set "INTERACTIVE=0"
for %%A in (%*) do if /i "%%~A"=="-UiSmokeTest" set "INTERACTIVE=0"
powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%SCRIPT%" %*
set "SETUP_EXIT_CODE=%ERRORLEVEL%"
if "%SETUP_EXIT_CODE%"=="0" exit /b 0
echo.
echo Mission Control setup failed with exit code %SETUP_EXIT_CODE%.
if "%INTERACTIVE%"=="1" (
    echo Review the error above. Press any key to close this window.
    pause >nul
)
exit /b %SETUP_EXIT_CODE%
