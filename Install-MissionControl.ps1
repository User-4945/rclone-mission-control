[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "Medium")]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$RcloneInstallPath,

    [string]$SourcePath = $PSScriptRoot,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$sourceRoot = [System.IO.Path]::GetFullPath($SourcePath)
$targetRoot = [System.IO.Path]::GetFullPath($RcloneInstallPath)
$rclonePath = Join-Path $targetRoot "rclone.exe"

if (-not (Test-Path -LiteralPath $sourceRoot -PathType Container)) {
    throw "Source folder does not exist: $sourceRoot"
}
if (-not (Test-Path -LiteralPath $rclonePath -PathType Leaf)) {
    throw "No rclone.exe was found in '$targetRoot'. Choose the folder containing the existing Rclone executable."
}

$appFiles = @(
    "check-rclone.ps1",
    "dashboard.html",
    "favicon.svg",
    "Install-MissionControl.ps1",
    "LICENSE",
    "mission-control.ico",
    "mount-clouds.bat",
    "mount-clouds.ps1",
    "MissionControlSetup.bat",
    "MissionControlSetup.ps1",
    "MissionControl.Desktop.exe",
    "mounts.example.json",
    "oauth-reconnect.ps1",
    "oauth-repair.ps1",
    "oauth-repair.vbs",
    "README.md",
    "rclone-common.ps1",
    "run-clouds-hidden.vbs",
    "settings.example.json",
    "Setup-MissionControl.ps1",
    "Start-MissionControl.bat",
    "Start-MissionControl.ps1",
    "start-api-hidden.vbs",
    "start-api.ps1",
    "Uninstall-MissionControl.bat",
    "Uninstall-MissionControl.ps1",
    "docs\release-notes-v0.1.0-preview.md",
    "docs\release-notes-v0.1.2-beta.md",
    "docs\release-notes-v0.1.2.md",
    "docs\roadmap.md",
    "docs\screenshots\overview.png",
    "docs\screenshots\incident-drawer.png",
    "docs\screenshots\recovery-result.png"
)

$missingFiles = @($appFiles | Where-Object {
    -not (Test-Path -LiteralPath (Join-Path $sourceRoot $_) -PathType Leaf)
})
if ($missingFiles.Count -gt 0) {
    throw "The source package is incomplete. Missing: $($missingFiles -join ', ')"
}

$conflicts = @($appFiles | Where-Object {
    Test-Path -LiteralPath (Join-Path $targetRoot $_) -PathType Leaf
})
$runtimeCreates = @(@("settings.json", "mounts.json") | Where-Object {
    -not (Test-Path -LiteralPath (Join-Path $targetRoot $_))
})

Write-Host ""
Write-Host "Install target: $targetRoot"
Write-Host "Rclone executable: $rclonePath"
Write-Host "Files to install: $($appFiles.Count)"
if ($conflicts.Count -gt 0) {
    Write-Host "Recognized Mission Control files that will be replaced:"
    $conflicts | ForEach-Object { Write-Host "  $(Join-Path $targetRoot $_)" }
}
else {
    Write-Host "No existing application-file conflicts."
}
if ($runtimeCreates.Count -gt 0) {
    Write-Host "Local defaults to create (existing preferences are preserved): $($runtimeCreates -join ', ')"
}
else {
    Write-Host "Existing settings.json and mounts.json will be preserved."
}
Write-Host "rclone.exe, Rclone configuration, logs, status snapshots, and recovery state are never installer targets."

if (-not $PSCmdlet.ShouldProcess($targetRoot, "Install Rclone Mission Control files")) {
    return
}

if (-not $Force) {
    $answer = Read-Host "Type INSTALL to continue"
    if ($answer -cne "INSTALL") {
        Write-Host "Installation cancelled; no files were changed."
        return
    }
}

$desktopPath = Join-Path $targetRoot "MissionControl.Desktop.exe"
$runningDesktop = Get-Process -Name MissionControl.Desktop -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -eq $desktopPath }
if ($runningDesktop) {
    throw "Close Rclone Mission Control, then retry setup. No application files were changed."
}
foreach ($relativePath in $appFiles) {
    $destination = Join-Path $targetRoot $relativePath
    $destinationDirectory = Split-Path -Parent $destination
    if (-not (Test-Path -LiteralPath $destinationDirectory -PathType Container)) {
        New-Item -Path $destinationDirectory -ItemType Directory -Force | Out-Null
    }
    Copy-Item -LiteralPath (Join-Path $sourceRoot $relativePath) -Destination $destination -Force
}

foreach ($exampleName in @("settings", "mounts")) {
    $runtimePath = Join-Path $targetRoot "$exampleName.json"
    $examplePath = Join-Path $targetRoot "$exampleName.example.json"
    if (-not (Test-Path -LiteralPath $runtimePath -PathType Leaf)) {
        Copy-Item -LiteralPath $examplePath -Destination $runtimePath
    }
}

Write-Host ""
Write-Host "Mission Control was installed alongside rclone.exe."
Write-Host "Run MissionControlSetup.bat to review remotes and optional drive mappings."
Write-Host "Launch Mission Control from the Start menu, or run Start-MissionControl.bat."
Write-Host "To remove only Mission Control application files later, run Uninstall-MissionControl.bat."
