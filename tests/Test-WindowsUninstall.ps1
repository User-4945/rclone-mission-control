[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$RcloneExecutable
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
$fixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) `
    ("Rclone Mission Control uninstall " + [Guid]::NewGuid().ToString("N"))
$installRoot = Join-Path $fixtureRoot "Rclone install"
$programsRoot = Join-Path $fixtureRoot "Start Menu"

function Assert-True {
    param([Parameter(Mandatory)][object]$Condition, [Parameter(Mandatory)][string]$Message)
    if (-not [bool]$Condition) { throw $Message }
}

try {
    New-Item -Path $installRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $programsRoot -ItemType Directory -Force | Out-Null
    Copy-Item -LiteralPath $RcloneExecutable -Destination (Join-Path $installRoot "rclone.exe")
    $preservedContents = [ordered]@{
        "rclone.conf" = "[fixture]`ntype = alias`nremote = ."
        "settings.json" = '{"fixture":"settings"}'
        "mounts.json" = '{"mounts":[{"remote":"Fixture","drive":"Y:"}]}'
        "status.json" = '{"fixture":"status"}'
        "recovery-state.json" = '{"fixture":"recovery"}'
        "unrelated.txt" = "leave this file alone"
    }
    foreach ($entry in $preservedContents.GetEnumerator()) {
        [System.IO.File]::WriteAllText((Join-Path $installRoot $entry.Key), [string]$entry.Value,
            [System.Text.UTF8Encoding]::new($false))
    }
    $logsPath = Join-Path $installRoot "logs"
    New-Item -Path $logsPath -ItemType Directory -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $logsPath "fixture.log"), "preserve log",
        [System.Text.UTF8Encoding]::new($false))
    $rcloneHash = (Get-FileHash -LiteralPath (Join-Path $installRoot "rclone.exe") -Algorithm SHA256).Hash

    & (Join-Path $projectRoot "Install-MissionControl.ps1") `
        -RcloneInstallPath $installRoot -SourcePath $projectRoot -Force

    $shell = New-Object -ComObject WScript.Shell
    $shortcutPath = Join-Path $programsRoot "Rclone Mission Control.lnk"
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = Join-Path $installRoot "MissionControl.Desktop.exe"
    $shortcut.WorkingDirectory = $installRoot
    $shortcut.Save()

    & (Join-Path $installRoot "Uninstall-MissionControl.ps1") `
        -InstallPath $installRoot -StartMenuProgramsPath $programsRoot -Force -Confirm:$false

    Assert-True (-not (Test-Path -LiteralPath (Join-Path $installRoot "dashboard.html"))) `
        "The uninstaller did not remove a recognized Mission Control application file."
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $installRoot "Uninstall-MissionControl.ps1"))) `
        "The uninstaller did not remove itself."
    Assert-True (-not (Test-Path -LiteralPath $shortcutPath)) `
        "The uninstaller did not remove the matching Mission Control Start menu shortcut."
    Assert-True ((Get-FileHash -LiteralPath (Join-Path $installRoot "rclone.exe") -Algorithm SHA256).Hash -eq $rcloneHash) `
        "The uninstaller changed or removed rclone.exe."
    foreach ($entry in $preservedContents.GetEnumerator()) {
        $actual = [System.IO.File]::ReadAllText((Join-Path $installRoot $entry.Key), [System.Text.Encoding]::UTF8)
        Assert-True ($actual -ceq [string]$entry.Value) `
            "The uninstaller changed or removed protected file '$($entry.Key)'."
    }
    Assert-True ([System.IO.File]::ReadAllText((Join-Path $logsPath "fixture.log"),
        [System.Text.Encoding]::UTF8) -ceq "preserve log") `
        "The uninstaller changed or removed logs."
    Assert-True (Test-Path -LiteralPath $installRoot -PathType Container) `
        "The uninstaller removed the containing Rclone folder."
    Write-Output "PASS: allowlist-only uninstall preserved Rclone, configuration, mappings, snapshots, logs, and unrelated files"
}
finally {
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        if (-not (Test-Path -LiteralPath $fixtureRoot)) { break }
        try {
            Remove-Item -LiteralPath $fixtureRoot -Recurse -Force -ErrorAction Stop
            break
        }
        catch {
            if ($attempt -eq 19) { throw }
            Start-Sleep -Milliseconds 250
        }
    }
}
