[CmdletBinding()]
param(
    [ValidateRange(1024, 65535)]
    [int]$Port = 18090,

    [string]$FixtureRoot = (Join-Path ([System.IO.Path]::GetTempPath()) "RcloneMissionControlDemo")
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot

if (Test-Path -LiteralPath $FixtureRoot) {
    throw "Synthetic fixture path already exists; choose a new path or remove this test fixture first: $FixtureRoot"
}
New-Item -Path $FixtureRoot -ItemType Directory -Force | Out-Null

try {
    foreach ($file in @(
        "rclone-common.ps1",
        "check-rclone.ps1",
        "start-api.ps1",
        "mount-clouds.ps1",
        "oauth-repair.ps1",
        "oauth-reconnect.ps1",
        "dashboard.html",
        "favicon.svg",
        "run-clouds-hidden.vbs"
    )) {
        Copy-Item -LiteralPath (Join-Path $ProjectRoot $file) -Destination (Join-Path $FixtureRoot $file)
    }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "fixtures\mock-rclone.cmd") `
        -Destination (Join-Path $FixtureRoot "mock-rclone.cmd")

    [System.IO.File]::WriteAllLines(
        (Join-Path $FixtureRoot "remotes.txt"),
        @("Box Work", "Archive Europe", "Google Drive for Demo"),
        [System.Text.Encoding]::ASCII
    )
    [System.IO.File]::WriteAllText(
        (Join-Path $FixtureRoot "scenario.txt"),
        "mixed-demo",
        [System.Text.Encoding]::ASCII
    )
    [System.IO.File]::WriteAllText(
        (Join-Path $FixtureRoot "settings.json"),
        (@{
            rcloneExecutable = "mock-rclone.cmd"
            logDirectory = "logs"
            unattendedRecovery = $false
            mountOptions = @()
        } | ConvertTo-Json -Depth 4),
        [System.Text.Encoding]::UTF8
    )
    [System.IO.File]::WriteAllText(
        (Join-Path $FixtureRoot "mounts.json"),
        '{"mounts":[]}',
        [System.Text.Encoding]::ASCII
    )
    $logDirectory = Join-Path $FixtureRoot "logs"
    New-Item -Path $logDirectory -ItemType Directory -Force | Out-Null
    [System.IO.File]::WriteAllLines(
        (Join-Path $logDirectory "Box_Work.log"),
        @(
            '2026/12/14 17:42:10 ERROR : invalid_grant token=mock-secret contact=operator@example.com',
            '2026/12/14 17:41:58 INFO  : background maintenance completed'
        ),
        [System.Text.Encoding]::ASCII
    )

    . (Join-Path $FixtureRoot "rclone-common.ps1")
    & (Join-Path $FixtureRoot "check-rclone.ps1") -NoUi -ProjectRoot $FixtureRoot | Out-Null

    $now = (Get-Date).ToString("o")
    Write-AtomicJsonFile -Path (Join-Path $FixtureRoot "recovery-state.json") -Value ([ordered]@{
        actionId = "synthetic-recovery-verified"
        action = "oauth-reconnect"
        remote = "Archive Europe"
        state = "recovered"
        message = "Synthetic fresh health check verified access."
        updatedAt = $now
        verifiedAt = $now
    }) -Depth 6

    Write-Host "Synthetic dashboard data only; no live account or mount actions are used."
    Write-Host "Open http://localhost:$Port/"
    Write-Host "Press Ctrl+C to stop the local fixture API."
    & (Join-Path $FixtureRoot "start-api.ps1") -Port $Port
}
finally {
    if (Test-Path -LiteralPath $FixtureRoot) {
        Remove-Item -LiteralPath $FixtureRoot -Recurse -Force
    }
}
