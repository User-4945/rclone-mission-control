[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LegacyRoot,
    [Parameter(Mandatory)][string]$ReferenceRoot
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$legacy = (Resolve-Path -LiteralPath $LegacyRoot).ProviderPath
$reference = (Resolve-Path -LiteralPath $ReferenceRoot).ProviderPath
if ($legacy -eq $reference) { throw 'Select an independent reference package.' }
if (-not (Test-Path -LiteralPath (Join-Path $legacy 'rclone.exe') -PathType Leaf)) {
    throw 'The selected legacy directory does not contain rclone.exe.'
}
# Only inspect named application assets. Shared documentation, local state and Rclone are excluded.
foreach ($name in @(
    'MissionControl.Desktop.exe','MissionControlSetup.ps1','MissionControlSetup.bat',
    'Install-MissionControl.ps1','Setup-MissionControl.ps1','Start-MissionControl.ps1',
    'Start-MissionControl.bat','check-rclone.ps1','dashboard.html','mission-control.ico',
    'favicon.svg','mount-clouds.ps1','mount-clouds.bat','oauth-reconnect.ps1',
    'oauth-repair.ps1','oauth-repair.vbs','rclone-common.ps1','run-clouds-hidden.vbs',
    'start-api.ps1','start-api-hidden.vbs','settings.example.json','mounts.example.json'
)) {
    $candidate = Join-Path $legacy $name
    if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
    $source = Join-Path $reference $name
    $classification = 'Unverified'
    if ((Get-Item -LiteralPath $candidate).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        $classification = 'Linked file'
    } elseif (Test-Path -LiteralPath $source -PathType Leaf) {
        $classification = if ((Get-FileHash -LiteralPath $source).Hash -eq
            (Get-FileHash -LiteralPath $candidate).Hash) { 'Reference match' } else { 'Different content' }
    }
    [pscustomobject]@{ Name = $name; Classification = $classification }
}
