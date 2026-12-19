[CmdletBinding()]
param(
    [ValidateRange(1024, 65535)]
    [int]$Port = 8080,

    [switch]$Foreground,

    [switch]$NoBrowser,

    [ValidateRange(5, 120)]
    [int]$ReadyTimeoutSeconds = 30
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$commonScript = Join-Path $PSScriptRoot "rclone-common.ps1"
if (-not (Test-Path -LiteralPath $commonScript -PathType Leaf)) {
    throw "Mission Control helper module was not found: $commonScript"
}
. $commonScript

if (-not $NoBrowser -and -not $Foreground) {
    $desktopExecutable = Join-Path $PSScriptRoot "MissionControl.Desktop.exe"
    if (-not (Test-Path -LiteralPath $desktopExecutable -PathType Leaf)) {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show(
            "The Mission Control desktop shell is missing. Reinstall from the preview package or run Build-PreviewRelease.ps1 from the source checkout.",
            "Rclone Mission Control",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
        throw "Mission Control desktop shell was not found: $desktopExecutable"
    }

    $runtimeStatus = Get-MissionControlDesktopRuntimeStatus
    if (-not $runtimeStatus.Ready) {
        $missing = $runtimeStatus.Missing -join [Environment]::NewLine
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show(
            "Mission Control requires these desktop components:`n`n$missing`n`nInstall the .NET 10 Desktop Runtime from $($runtimeStatus.DotNetDownload) and the Evergreen WebView2 Runtime from $($runtimeStatus.WebViewDownload), then try again.",
            "Desktop requirements missing",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
        throw "Mission Control desktop requirements are missing: $missing"
    }

    Start-Process -FilePath $desktopExecutable -WorkingDirectory $PSScriptRoot | Out-Null
    return
}

$apiScript = Join-Path $PSScriptRoot "start-api.ps1"
if (-not (Test-Path -LiteralPath $apiScript -PathType Leaf)) {
    throw "Mission Control API script was not found: $apiScript"
}
$settings = Get-ControlCenterSettings -ProjectRoot $PSScriptRoot
$rclone = Resolve-RcloneExecutable -ProjectRoot $PSScriptRoot -Settings $settings
if (-not $rclone) {
    throw "The configured Rclone executable could not be found. Check the installation path in settings.json."
}

$dashboardUri = "http://localhost:$Port/"
$existingApi = $false
try {
    $response = Invoke-WebRequest -Uri $dashboardUri -TimeoutSec 2 -UseBasicParsing
    if ($response.StatusCode -eq 200) {
        $apiStatus = Invoke-RestMethod -Uri "http://localhost:$Port/status" -TimeoutSec 2
        $existingApi = $apiStatus -and
            $apiStatus.PSObject.Properties["remotes"] -and
            $apiStatus.PSObject.Properties["snapshotStale"]
    }
}
catch {
    $existingApi = $false
}

$serverProcess = $null
if (-not $existingApi) {
    $snapshotPath = Join-Path $PSScriptRoot "status.json"
    $hasCompletedCheck = $false
    if (Test-Path -LiteralPath $snapshotPath -PathType Leaf) {
        try {
            $snapshot = Get-Content -LiteralPath $snapshotPath -Raw -Encoding UTF8 |
                ConvertFrom-Json -ErrorAction Stop
            $checkedAtProperty = $snapshot.PSObject.Properties["checkedAt"]
            $hasCompletedCheck = $checkedAtProperty -and $checkedAtProperty.Value
        }
        catch {
            Write-Warning "The existing status snapshot could not be read; running a fresh monitoring check."
        }
    }

    if (-not $hasCompletedCheck) {
        $healthScript = Join-Path $PSScriptRoot "check-rclone.ps1"
        if (-not (Test-Path -LiteralPath $healthScript -PathType Leaf)) {
            throw "Mission Control health checker was not found: $healthScript"
        }
        Write-Host "Running the first monitoring-only health check..."
        & $healthScript -NoUi -ProjectRoot $PSScriptRoot
    }

    $powershellExe = (Get-Command "powershell.exe" -ErrorAction Stop).Source
    $scriptArgument = $apiScript.Replace("'", "''")
    $bootstrapCommand = "& '$scriptArgument' -Port $Port"
    $encodedCommand = [Convert]::ToBase64String(
        [System.Text.Encoding]::Unicode.GetBytes($bootstrapCommand)
    )
    $arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -EncodedCommand $encodedCommand"
    $windowStyle = if ($Foreground) { "Normal" } else { "Hidden" }
    $startParameters = @{
        FilePath = $powershellExe
        ArgumentList = $arguments
        WorkingDirectory = $PSScriptRoot
        WindowStyle = $windowStyle
        PassThru = $true
    }
    if (-not $Foreground) {
        $logDirectory = Join-Path $PSScriptRoot "logs"
        if (-not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
            New-Item -Path $logDirectory -ItemType Directory -Force | Out-Null
        }
        $startParameters.RedirectStandardOutput = Join-Path $logDirectory "api-stdout.log"
        $startParameters.RedirectStandardError = Join-Path $logDirectory "api-stderr.log"
    }
    $serverProcess = Start-Process @startParameters
}

$deadline = (Get-Date).AddSeconds($ReadyTimeoutSeconds)
$ready = $existingApi
while (-not $ready -and (Get-Date) -lt $deadline) {
    if ($serverProcess -and $serverProcess.HasExited) {
        $errorLog = Join-Path $PSScriptRoot "logs\api-stderr.log"
        $details = if (-not $Foreground -and (Test-Path -LiteralPath $errorLog)) {
            (Get-Content -LiteralPath $errorLog -Tail 30 -ErrorAction SilentlyContinue) -join " "
        }
        else {
            "Check the foreground PowerShell window."
        }
        throw "The local API exited before becoming ready. $details Port: $Port."
    }
    try {
        $response = Invoke-WebRequest -Uri $dashboardUri -TimeoutSec 2 -UseBasicParsing
        $ready = $response.StatusCode -eq 200
    }
    catch {
        Start-Sleep -Milliseconds 300
    }
}
if (-not $ready) {
    if ($serverProcess -and -not $serverProcess.HasExited) {
        Stop-Process -Id $serverProcess.Id -ErrorAction SilentlyContinue
    }
    throw "The local API did not become ready within $ReadyTimeoutSeconds seconds at $dashboardUri."
}

if (-not $NoBrowser) {
    Start-Process -FilePath $dashboardUri | Out-Null
    Write-Host "Rclone Mission Control is open at $dashboardUri"
}
else {
    Write-Host "Rclone Mission Control is ready at $dashboardUri"
}
if ($Foreground -and $serverProcess) {
    Write-Host "The API is running in the foreground. Close its PowerShell window or press Ctrl+C there to stop it."
    $serverProcess.WaitForExit()
}
