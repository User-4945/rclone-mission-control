@echo off
setlocal EnableExtensions

set "ROOT=%~dp0"
set "SCENARIO=normal"
set "REMOTES_FILE=%ROOT%remotes.txt"
set "SCENARIO_FILE=%ROOT%scenario.txt"

if exist "%SCENARIO_FILE%" (
    set /p SCENARIO=<"%SCENARIO_FILE%"
)
if not defined SCENARIO set "SCENARIO=normal"

if not "%RCLONE_MOCK_TRACE%"=="" echo scenario=%SCENARIO% args=%*>>"%RCLONE_MOCK_TRACE%"

if /I "%~1"=="listremotes" goto :listremotes
if /I "%~1"=="config" if /I "%~2"=="redacted" goto :config_redacted
if /I "%~1"=="config" if /I "%~2"=="reconnect" goto :config_reconnect
if /I "%~1"=="lsd" goto :lsd
if /I "%~1"=="about" goto :about
exit /b 2

:listremotes
if /I "%SCENARIO%"=="discovery-fail" goto :discovery_fail
if exist "%REMOTES_FILE%" for /f "usebackq delims=" %%R in ("%REMOTES_FILE%") do echo %%R:
exit /b 0

:discovery_fail
echo refresh_token=mock-secret >&2
exit /b 17

:config_redacted
if exist "%REMOTES_FILE%" for /f "usebackq delims=" %%R in ("%REMOTES_FILE%") do (
    echo [%%R]
    echo type = mock
)
exit /b 0

:config_reconnect
exit /b 0

:lsd
if /I "%SCENARIO%"=="gated" goto :gated_lsd
if /I "%SCENARIO%"=="access-fail" goto :access_fail
if /I "%SCENARIO%"=="auth-fail" goto :auth_fail
if /I "%SCENARIO%"=="reconnect-unverified" goto :access_fail
if /I "%SCENARIO%"=="mixed-demo" if /I "%~2"=="Box Work:" goto :auth_fail
if /I "%SCENARIO%"=="slow" timeout /t 3 >nul
exit /b 0

:gated_lsd
powershell.exe -NoProfile -NonInteractive -Command "$deadline=[DateTime]::UtcNow.AddSeconds(15); while (-not (Test-Path -LiteralPath $env:RCLONE_MOCK_GATE)) { if ([DateTime]::UtcNow -ge $deadline) { Write-Error 'Fixture health-check gate timed out.'; exit 3 }; Start-Sleep -Milliseconds 100 }"
exit /b %ERRORLEVEL%

:access_fail
echo request timed out
exit /b 1

:auth_fail
echo invalid_grant: refresh_token=mock-secret token expired
exit /b 1

:about
if /I "%SCENARIO%"=="no-quota" goto :no_quota
echo {"total":1000000000,"used":250000000,"free":750000000}
exit /b 0

:no_quota
echo quota is unavailable
exit /b 1
