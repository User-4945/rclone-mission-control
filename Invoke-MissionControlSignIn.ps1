[CmdletBinding()]
param([switch]$LaunchDesktop,[switch]$MountDrives,[switch]$Minimized)
$ErrorActionPreference = "Stop"
if ($LaunchDesktop) {
    $style = if ($Minimized) { "Minimized" } else { "Normal" }
    Start-Process -FilePath (Join-Path $PSScriptRoot "MissionControl.Desktop.exe") -WorkingDirectory $PSScriptRoot -WindowStyle $style
}
if ($MountDrives) { & (Join-Path $PSScriptRoot "Start-AutoMount.ps1") }
