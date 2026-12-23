[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
$startupManager = Join-Path $projectRoot "Set-MissionControlStartup.ps1"
$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ("MissionControl-Startup-" + [guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($fixtureRoot)

try {
    & $startupManager -Action Enable -LaunchDesktop -StartupDirectory $fixtureRoot -Confirm:$false
    $status = & $startupManager -Action Status -StartupDirectory $fixtureRoot
    if (-not $status.Enabled -or [IO.Path]::GetFileName($status.Target) -ine "wscript.exe" -or
        $status.Arguments -notmatch '(?i)start-signin-hidden\.vbs' -or
        $status.Arguments -notmatch '(?:^|\s)-LaunchDesktop(?:\s|$)' -or
        $status.Arguments -match '(?:^|\s)-MountDrives(?:\s|$)') {
        throw "Desktop-only Startup Apps registration was not saved correctly."
    }

    & $startupManager -Action Enable -LaunchDesktop -MountDrives -StartupDirectory $fixtureRoot -Confirm:$false
    $status = & $startupManager -Action Status -StartupDirectory $fixtureRoot
    if ([IO.Path]::GetFileName($status.Target) -ine "wscript.exe" -or
        $status.Arguments -notmatch '(?i)start-signin-hidden\.vbs' -or
        $status.Arguments -notmatch '(?:^|\s)-MountDrives(?:\s|$)') {
        throw "The existing Startup Apps entry was not updated for AutoMount."
    }

    & $startupManager -Action Disable -StartupDirectory $fixtureRoot -Confirm:$false
    if ((& $startupManager -Action Status -StartupDirectory $fixtureRoot).Enabled) {
        throw "The owned Startup Apps entry was not removed."
    }

    $legacyRoot = Join-Path $fixtureRoot "LegacyRclone"
    $legacyBackups = Join-Path $fixtureRoot "LegacyBackups"
    [void][IO.Directory]::CreateDirectory($legacyRoot)
    foreach ($name in @("rclone.exe", "run-clouds-hidden.vbs", "mount-clouds.ps1")) {
        [IO.File]::WriteAllText((Join-Path $legacyRoot $name), "fixture")
    }
    $shell = New-Object -ComObject WScript.Shell
    $legacyPath = Join-Path $fixtureRoot "run-clouds-hidden.lnk"
    $legacy = $shell.CreateShortcut($legacyPath)
    $legacy.TargetPath = Join-Path $legacyRoot "run-clouds-hidden.vbs"
    $legacy.WorkingDirectory = $legacyRoot
    $legacy.Save()
    $legacyStatus = & $startupManager -Action Status -StartupDirectory $fixtureRoot
    if (-not $legacyStatus.LegacyShortcutDetected -or -not $legacyStatus.LegacyShortcutOwned) {
        throw "The verified legacy Mission Control startup shortcut was not detected."
    }
    & $startupManager -Action Enable -LaunchDesktop -MountDrives -StartupDirectory $fixtureRoot `
        -LegacyBackupDirectory $legacyBackups -Confirm:$false
    if ((Test-Path -LiteralPath $legacyPath) -or
        @(Get-ChildItem -LiteralPath $legacyBackups -Filter "run-clouds-hidden.*.lnk").Count -ne 1) {
        throw "The verified legacy startup shortcut was not backed up and disabled."
    }
    & $startupManager -Action Disable -StartupDirectory $fixtureRoot -Confirm:$false

    $unverifiedLegacy = $shell.CreateShortcut($legacyPath)
    $unverifiedLegacy.TargetPath = Join-Path $env:SystemRoot "System32\notepad.exe"
    $unverifiedLegacy.Description = "Unrelated startup entry"
    $unverifiedLegacy.Save()
    $legacyBlocked = $false
    try {
        & $startupManager -Action Enable -LaunchDesktop -StartupDirectory $fixtureRoot `
            -LegacyBackupDirectory $legacyBackups -Confirm:$false
    }
    catch {
        $legacyBlocked = $_.Exception.Message -like "*legacy startup shortcut conflict*"
    }
    if (-not $legacyBlocked -or -not (Test-Path -LiteralPath $legacyPath -PathType Leaf)) {
        throw "An unverified legacy-named startup shortcut was not protected."
    }
    [IO.File]::Delete($legacyPath)

    $path = Join-Path $fixtureRoot "Rclone Mission Control.lnk"
    $unowned = $shell.CreateShortcut($path)
    $unowned.TargetPath = Join-Path $env:SystemRoot "System32\notepad.exe"
    $unowned.Description = "Unrelated startup entry"
    $unowned.Save()
    $blocked = $false
    try {
        & $startupManager -Action Enable -LaunchDesktop -StartupDirectory $fixtureRoot -Confirm:$false
    }
    catch {
        $blocked = $_.Exception.Message -like "*shortcut name is in use*"
    }
    if (-not $blocked -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "An unrelated Startup Apps shortcut was not protected."
    }

    "PASS: owned Startup Apps lifecycle, verified legacy migration and collision protection."
}
finally {
    if (Test-Path -LiteralPath $fixtureRoot -PathType Container) {
        [IO.Directory]::Delete($fixtureRoot, $true)
    }
}
