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
    if (-not $status.Enabled -or $status.Arguments -notmatch '(?:^|\s)-LaunchDesktop(?:\s|$)' -or
        $status.Arguments -match '(?:^|\s)-MountDrives(?:\s|$)') {
        throw "Desktop-only Startup Apps registration was not saved correctly."
    }

    & $startupManager -Action Enable -LaunchDesktop -MountDrives -StartupDirectory $fixtureRoot -Confirm:$false
    $status = & $startupManager -Action Status -StartupDirectory $fixtureRoot
    if ($status.Arguments -notmatch '(?:^|\s)-MountDrives(?:\s|$)') {
        throw "The existing Startup Apps entry was not updated for AutoMount."
    }

    & $startupManager -Action Disable -StartupDirectory $fixtureRoot -Confirm:$false
    if ((& $startupManager -Action Status -StartupDirectory $fixtureRoot).Enabled) {
        throw "The owned Startup Apps entry was not removed."
    }

    $path = Join-Path $fixtureRoot "Rclone Mission Control.lnk"
    $shell = New-Object -ComObject WScript.Shell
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

    "PASS: owned Startup Apps enable, AutoMount update, disable and collision protection."
}
finally {
    if (Test-Path -LiteralPath $fixtureRoot -PathType Container) {
        [IO.Directory]::Delete($fixtureRoot, $true)
    }
}
