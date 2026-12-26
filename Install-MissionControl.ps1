[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "Medium")]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$RcloneInstallPath,

    [string]$SourcePath = $PSScriptRoot,

    [string]$ApplicationDirectory,

    [switch]$ImportLegacySettings,

    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$sourceRoot = [System.IO.Path]::GetFullPath($SourcePath)
$targetRoot = [System.IO.Path]::GetFullPath($RcloneInstallPath)
$rclonePath = Join-Path $targetRoot "rclone.exe"
if ($ApplicationDirectory) {
    $targetRoot = [System.IO.Path]::GetFullPath($ApplicationDirectory)
    if (Test-Path -LiteralPath (Join-Path $targetRoot "rclone.exe")) {
        throw "Choose a separate Mission Control application folder."
    }
    if ((Test-Path -LiteralPath $targetRoot) -and
        (Get-ChildItem -LiteralPath $targetRoot -Force | Select-Object -First 1) -and
        -not (Test-Path -LiteralPath (Join-Path $targetRoot "mission-control-install.json") -PathType Leaf)) {
        throw "The selected application folder contains an unrecognized installation."
    }
}

if (-not (Test-Path -LiteralPath $sourceRoot -PathType Container)) {
    throw "Source folder does not exist: $sourceRoot"
}
if (-not (Test-Path -LiteralPath $rclonePath -PathType Leaf)) {
    throw "No rclone.exe was found in '$targetRoot'. Choose the folder containing the existing Rclone executable."
}

$appFiles = @(
    "check-rclone.ps1",
    "CODE_SIGNING_POLICY.md",
    "dashboard.html",
    "favicon.svg",
    "Install-MissionControl.ps1",
    "LICENSE",
    "licenses\Microsoft.NET-Library-LICENSE.txt",
    "licenses\Microsoft.Web.WebView2-LICENSE.txt",
    "licenses\Microsoft.Web.WebView2-NOTICE.txt",
    "licenses\Microsoft.WindowsDesktop-THIRD-PARTY-NOTICES.txt",
    "mission-control.ico",
    "mount-clouds.bat",
    "mount-clouds.ps1",
    "mount-preferences.ps1",
    "Start-AutoMount.ps1",
    "Uninstall-MissionControl.ps1",
    "Set-MissionControlStartup.ps1",
    "Invoke-MissionControlSignIn.ps1",
    "MissionControlSetup.bat",
    "MissionControlSetup.ps1",
    "MissionControl.Desktop.exe",
    "mounts.example.json",
    "oauth-reconnect.ps1",
    "oauth-repair.ps1",
    "oauth-repair.vbs",
    "PRIVACY.md",
    "README.md",
    "rclone-common.ps1",
    "run-clouds-hidden.vbs",
    "SECURITY.md",
    "settings.example.json",
    "Setup-MissionControl.ps1",
    "Start-MissionControl.bat",
    "Start-MissionControl.ps1",
    "start-api-hidden.vbs",
    "start-signin-hidden.vbs",
    "start-api.ps1",
    "THIRD-PARTY-NOTICES.md",
    "version.txt",
    "version.ps1",
    "docs\release-notes-v0.1.0-preview.md",
    "docs\release-notes-v0.1.2-beta.md",
    "docs\release-notes-v0.1.4-alpha.md",
    "docs\release-notes-v0.1.5-alpha.md",
    "docs\release-notes-v0.1.8-alpha-3.md",
    "docs\release-notes-v0.1.9-alpha.md",
    "docs\release-notes-v0.1.9-alpha.1.md",
    "docs\release-notes-v0.2.0-alpha.md",
    "docs\screenshots\desktop-light.png",
    "docs\screenshots\desktop-dark.png",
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

. (Join-Path $sourceRoot "version.ps1")
$productVersion = Get-MissionControlVersion -ProjectRoot $sourceRoot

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
        $legacyFile = Join-Path $RcloneInstallPath "$exampleName.json"
        if ($ApplicationDirectory -and $ImportLegacySettings -and (Test-Path -LiteralPath $legacyFile -PathType Leaf)) {
            $legacy = Get-Content -LiteralPath $legacyFile -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
            if ($exampleName -eq "settings") {
                $legacy | Add-Member -Force -NotePropertyName rcloneExecutable -NotePropertyValue $rclonePath
                [IO.File]::WriteAllText($runtimePath, ($legacy | ConvertTo-Json -Depth 32))
            } else {
                Copy-Item -LiteralPath $legacyFile -Destination $runtimePath
            }
        } elseif ($ApplicationDirectory -and $exampleName -eq "settings") {
            $initialSettings = Get-Content -LiteralPath $examplePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $initialSettings.rcloneExecutable = $rclonePath
            [IO.File]::WriteAllText($runtimePath, ($initialSettings | ConvertTo-Json -Depth 12))
        } else {
            Copy-Item -LiteralPath $examplePath -Destination $runtimePath
        }
    }
}

if ($ApplicationDirectory -and $ImportLegacySettings) {
    foreach ($stateName in @("status.json", "recovery-state.json", "notification-state.json")) {
        $legacyState = Join-Path $RcloneInstallPath $stateName
        $installedState = Join-Path $targetRoot $stateName
        if ((Test-Path -LiteralPath $legacyState -PathType Leaf) -and
            -not (Test-Path -LiteralPath $installedState)) {
            $legacyItem = Get-Item -LiteralPath $legacyState
            if ($legacyItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Refusing to import linked state file '$stateName'."
            }
            Copy-Item -LiteralPath $legacyState -Destination $installedState
        }
    }

    $legacyLogs = Join-Path $RcloneInstallPath "logs"
    $installedLogs = Join-Path $targetRoot "logs"
    if (Test-Path -LiteralPath $legacyLogs -PathType Container) {
        $legacyLogDirectory = Get-Item -LiteralPath $legacyLogs
        if ($legacyLogDirectory.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Refusing to import a linked logs directory."
        }
        New-Item -ItemType Directory -Path $installedLogs -Force | Out-Null
        foreach ($legacyLog in Get-ChildItem -LiteralPath $legacyLogs -File) {
            if ($legacyLog.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Refusing to import linked log file '$($legacyLog.Name)'."
            }
            $installedLog = Join-Path $installedLogs $legacyLog.Name
            if (-not (Test-Path -LiteralPath $installedLog)) {
                Copy-Item -LiteralPath $legacyLog.FullName -Destination $installedLog
            }
        }
    }
}

Write-Host ""
if ($ApplicationDirectory) {
    $installedFiles = @(foreach ($relativePath in $appFiles) {
        @{path=$relativePath; sha256=(Get-FileHash -LiteralPath (Join-Path $targetRoot $relativePath)).Hash}
    })
    . (Join-Path $sourceRoot "rclone-common.ps1")
    Write-AtomicJsonFile -Path (Join-Path $targetRoot "mission-control-install.json") -Value @{
        product="Rclone Mission Control"; version=$productVersion; files=$installedFiles
    }
}
$standardRoot = Join-Path ([Environment]::GetFolderPath("LocalApplicationData")) "Programs\Rclone Mission Control"
if ($ApplicationDirectory -and $targetRoot -eq $standardRoot) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Software\Microsoft\Windows\CurrentVersion\Uninstall\RcloneMissionControl")
    try {
        $key.SetValue("DisplayName","Rclone Mission Control")
        $key.SetValue("DisplayVersion",$productVersion)
        $key.SetValue("InstallLocation",$targetRoot)
        $key.SetValue("DisplayIcon",(Join-Path $targetRoot "mission-control.ico"))
        $uninstaller = Join-Path $targetRoot "Uninstall-MissionControl.ps1"
        $key.SetValue("UninstallString",('powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $uninstaller))
    } finally { $key.Dispose() }
}
Write-Host "Mission Control installed at $targetRoot."
Write-Host "Run MissionControlSetup.bat to review remotes and optional drive mappings."
Write-Host "Launch Mission Control from the Start menu, or run Start-MissionControl.bat."
