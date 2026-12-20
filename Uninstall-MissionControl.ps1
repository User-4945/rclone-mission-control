[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "High")]
param(
    [string]$InstallPath = $PSScriptRoot,
    [switch]$Force,
    [string]$StartMenuProgramsPath = [Environment]::GetFolderPath([Environment+SpecialFolder]::Programs)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$installRoot = [System.IO.Path]::GetFullPath($InstallPath)
if (-not (Test-Path -LiteralPath $installRoot -PathType Container)) {
    throw "Mission Control installation folder does not exist: $installRoot"
}

$appFiles = @(
    "check-rclone.ps1", "dashboard.html", "favicon.svg", "Install-MissionControl.ps1",
    "LICENSE", "mission-control.ico", "mount-clouds.bat", "mount-clouds.ps1",
    "MissionControlSetup.bat", "MissionControlSetup.ps1", "MissionControl.Desktop.exe",
    "mounts.example.json", "oauth-reconnect.ps1", "oauth-repair.ps1", "oauth-repair.vbs",
    "README.md", "rclone-common.ps1", "run-clouds-hidden.vbs", "settings.example.json",
    "Setup-MissionControl.ps1", "Start-MissionControl.bat", "Start-MissionControl.ps1",
    "start-api-hidden.vbs", "start-api.ps1",
    "docs\release-notes-v0.1.0-preview.md", "docs\release-notes-v0.1.2-beta.md",
    "docs\release-notes-v0.1.2.md", "docs\roadmap.md",
    "docs\screenshots\overview.png", "docs\screenshots\incident-drawer.png",
    "docs\screenshots\recovery-result.png", "Uninstall-MissionControl.bat",
    "Uninstall-MissionControl.ps1"
)
$protectedNames = @(
    "rclone.exe", "rclone.conf", "settings.json", "mounts.json", "status.json",
    "notification-state.json", "recovery-state.json"
)
if (@($appFiles | Where-Object { (Split-Path -Leaf $_) -in $protectedNames }).Count -ne 0) {
    throw "The Mission Control uninstall allowlist contains a protected Rclone or runtime file."
}

$desktopPath = Join-Path $installRoot "MissionControl.Desktop.exe"
$runningDesktop = @(Get-Process -Name "MissionControl.Desktop" -ErrorAction SilentlyContinue |
    Where-Object {
        try { $_.Path -and [System.IO.Path]::GetFullPath($_.Path) -ceq $desktopPath }
        catch { $false }
    })
if ($runningDesktop.Count -gt 0) {
    throw "Close Rclone Mission Control before uninstalling. No files were changed."
}

$apiScriptPath = Join-Path $installRoot "start-api.ps1"
$runningApi = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    $_.Name -in @("powershell.exe", "pwsh.exe") -and [string]$_.CommandLine -and
    ([string]$_.CommandLine).IndexOf($apiScriptPath, [StringComparison]::OrdinalIgnoreCase) -ge 0
})
if ($runningApi.Count -gt 0) {
    throw "Close the Mission Control local service before uninstalling. No files were changed."
}

$existingFiles = @($appFiles | ForEach-Object {
    $candidate = Join-Path $installRoot $_
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { $candidate }
})
if ($existingFiles.Count -eq 0) {
    throw "No recognized Rclone Mission Control application files were found in '$installRoot'."
}

$shortcutPath = Join-Path $StartMenuProgramsPath "Rclone Mission Control.lnk"
$removeShortcut = $false
if (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($shortcutPath)
        $shortcutTarget = if ($shortcut.TargetPath) {
            [System.IO.Path]::GetFullPath($shortcut.TargetPath)
        } else { "" }
        $removeShortcut = $shortcutTarget -ceq $desktopPath
    }
    catch {
        Write-Warning "The Start menu shortcut could not be inspected and will be preserved."
    }
}

Write-Host ""
Write-Host "Mission Control files to remove from: $installRoot"
$existingFiles | ForEach-Object { Write-Host "  $_" }
if ($removeShortcut) { Write-Host "  $shortcutPath" }
Write-Host ""
Write-Host "Protected and preserved: rclone.exe, rclone.conf, settings.json, mounts.json, status.json, logs, credentials, and recovery state."
Write-Host "The containing Rclone folder is never removed."

if (-not $PSCmdlet.ShouldProcess($installRoot, "Remove only recognized Rclone Mission Control application files")) {
    return
}
if (-not $Force) {
    $answer = Read-Host "Type UNINSTALL to continue"
    if ($answer -cne "UNINSTALL") {
        Write-Host "Uninstall cancelled; no files were changed."
        return
    }
}

if ($removeShortcut) { Remove-Item -LiteralPath $shortcutPath -Force }
$selfPath = [System.IO.Path]::GetFullPath($PSCommandPath)
foreach ($file in @($existingFiles | Where-Object { $_ -cne $selfPath })) {
    Remove-Item -LiteralPath $file -Force
}
foreach ($directory in @((Join-Path $installRoot "docs\screenshots"), (Join-Path $installRoot "docs"))) {
    if ((Test-Path -LiteralPath $directory -PathType Container) -and
        @(Get-ChildItem -LiteralPath $directory -Force).Count -eq 0) {
        Remove-Item -LiteralPath $directory -Force
    }
}

Write-Host "Rclone Mission Control application files were removed. Rclone and all runtime configuration/data were preserved."
Remove-Item -LiteralPath $selfPath -Force
