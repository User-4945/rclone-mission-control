[CmdletBinding()]
param(
    [string]$OutputPath,

    [string]$DotNetPath = "dotnet.exe"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = [System.IO.Path]::GetFullPath($PSScriptRoot)
. (Join-Path $ProjectRoot "version.ps1")
$productVersion = Get-MissionControlVersion -ProjectRoot $ProjectRoot
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $ProjectRoot "dist\Rclone-Mission-Control-v$productVersion.zip"
}
$dotnetCommand = Get-Command $DotNetPath -ErrorAction SilentlyContinue
if (-not $dotnetCommand -or -not (Test-Path -LiteralPath $dotnetCommand.Source -PathType Leaf)) {
    throw ".NET 10 SDK was not found. Install the .NET 10 SDK or pass its dotnet.exe path with -DotNetPath."
}
$desktopProject = Join-Path $ProjectRoot "desktop\MissionControl.Desktop.csproj"
$desktopPublish = Join-Path $ProjectRoot "desktop\publish"
$desktopExecutable = Join-Path $desktopPublish "MissionControl.Desktop.exe"
New-Item -Path $desktopPublish -ItemType Directory -Force | Out-Null
& $dotnetCommand.Source restore $desktopProject --source "https://api.nuget.org/v3/index.json"
if ($LASTEXITCODE -ne 0) {
    throw ".NET desktop dependency restore failed with exit code $LASTEXITCODE."
}
& $dotnetCommand.Source publish $desktopProject `
    --configuration Release `
    --runtime win-x64 `
    --self-contained false `
    --output $desktopPublish `
    --no-restore
if ($LASTEXITCODE -ne 0) {
    throw "Mission Control desktop publish failed with exit code $LASTEXITCODE."
}
if (-not (Test-Path -LiteralPath $desktopExecutable -PathType Leaf)) {
    throw "The desktop publish did not produce the expected apphost: $desktopExecutable"
}
Copy-Item -LiteralPath $desktopExecutable `
    -Destination (Join-Path $ProjectRoot "MissionControl.Desktop.exe") -Force

$allowList = @(
    ".gitignore",
    "Directory.Build.props",
    "Build-PreviewRelease.ps1",
    "Build-Installer.ps1",
    "check-rclone.ps1",
    "CODE_SIGNING_POLICY.md",
    "dashboard.html",
    "favicon.svg",
    "desktop\ApiBootstrapper.cs",
    "desktop\App.xaml",
    "desktop\App.xaml.cs",
    "desktop\AssemblyInfo.cs",
    "desktop\MissionControl.Desktop.csproj",
    "desktop\MainWindow.xaml",
    "desktop\MainWindow.xaml.cs",
    "desktop\NativeWindowStyle.cs",
    "desktop\UpdateChecker.cs",
    "desktop\UpdateDownload.cs",
    "desktop\MainWindow.Updates.cs",
    "Install-MissionControl.ps1",
    "installer\MissionControl.Setup.csproj",
    "installer\Program.cs",
    "LICENSE",
    "licenses\Microsoft.NET-Library-LICENSE.txt",
    "licenses\Microsoft.Web.WebView2-LICENSE.txt",
    "licenses\Microsoft.Web.WebView2-NOTICE.txt",
    "licenses\Microsoft.WindowsDesktop-THIRD-PARTY-NOTICES.txt",
    "mission-control.ico",
    "MissionControl.Desktop.exe",
    "MissionControlSetup.bat",
    "MissionControlSetup.ps1",
    "mount-clouds.bat",
    "mount-clouds.ps1",
    "mount-preferences.ps1",
    "Start-AutoMount.ps1",
    "Uninstall-MissionControl.ps1",
    "Set-MissionControlStartup.ps1",
    "Invoke-MissionControlSignIn.ps1",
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
    "docs\screenshots\recovery-result.png",
    "tests\Start-SyntheticDashboard.ps1",
    "tests\Test-MissionControl.ps1",
    "tests\Test-VersionConsistency.ps1",
    "tests\Test-AutoMountPreferences.ps1",
    "tests\Test-WindowsSetup.ps1",
    "tests\Test-WindowsInstall.ps1",
    "tests\fixtures\mock-rclone.cmd",
    "version.txt",
    "version.ps1"
)

# Keep the release package contract aligned with the files the installer
# actually requires. This deliberately inspects the installer's constant
# $appFiles declaration so adding a runtime dependency cannot silently produce
# another archive that passes its own incomplete allowlist audit.
$installerScriptPath = Join-Path $ProjectRoot "Install-MissionControl.ps1"
$installerTokens = $null
$installerParseErrors = $null
$installerAst = [System.Management.Automation.Language.Parser]::ParseFile(
    $installerScriptPath,
    [ref]$installerTokens,
    [ref]$installerParseErrors
)
if ($installerParseErrors.Count -gt 0) {
    throw "Install-MissionControl.ps1 could not be parsed while validating the release contract."
}
$appFilesAssignment = $installerAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
        $node.Left.VariablePath.UserPath -ceq "appFiles"
}, $true)
if (-not $appFilesAssignment) {
    throw "Install-MissionControl.ps1 does not declare the expected `$appFiles release contract."
}
try {
    $installerRequiredFiles = @($appFilesAssignment.Right.Expression.SafeGetValue())
}
catch {
    throw "Install-MissionControl.ps1 `$appFiles must remain a constant list for release validation."
}
$requiredFilesMissingFromAllowList = @($installerRequiredFiles | Where-Object { $_ -notin $allowList })
if ($requiredFilesMissingFromAllowList.Count -gt 0) {
    throw "Release allowlist omits installer-required files: $($requiredFilesMissingFromAllowList -join ', ')"
}

$missing = @($allowList | Where-Object {
    -not (Test-Path -LiteralPath (Join-Path $ProjectRoot $_) -PathType Leaf)
})
if ($missing.Count -gt 0) {
    throw "Release allowlist is incomplete: $($missing -join ', ')"
}

$resolvedOutput = [System.IO.Path]::GetFullPath($OutputPath)
$outputDirectory = Split-Path -Parent $resolvedOutput
if (-not (Test-Path -LiteralPath $outputDirectory -PathType Container)) {
    New-Item -Path $outputDirectory -ItemType Directory -Force | Out-Null
}

$stageRoot = Join-Path ([System.IO.Path]::GetTempPath()) `
    ("RcloneMissionControl-release-" + [Guid]::NewGuid().ToString("N"))
New-Item -Path $stageRoot -ItemType Directory -Force | Out-Null
try {
    foreach ($relativePath in $allowList) {
        $source = Join-Path $ProjectRoot $relativePath
        $destination = Join-Path $stageRoot $relativePath
        $destinationDirectory = Split-Path -Parent $destination
        if (-not (Test-Path -LiteralPath $destinationDirectory -PathType Container)) {
            New-Item -Path $destinationDirectory -ItemType Directory -Force | Out-Null
        }
        Copy-Item -LiteralPath $source -Destination $destination
    }

    $runtimeFileNames = @(
        "settings.json",
        "mounts.json",
        "status.json",
        "notification-state.json",
        "recovery-state.json",
        "rclone.conf",
        "rclone.exe"
    )
    $stagedFiles = @(Get-ChildItem -LiteralPath $stageRoot -Recurse -File)
    $unexpectedRuntimeFiles = @($stagedFiles | Where-Object {
        $_.Name -in $runtimeFileNames -or $_.Extension -in @(".log", ".lock", ".token", ".credentials", ".pfx", ".pem", ".key")
    })
    if (@($stagedFiles | Where-Object { $_.Extension -eq ".exe" -and $_.Name -ne "MissionControl.Desktop.exe" }).Count -gt 0) {
        throw "Release staging contains an executable outside the Mission Control desktop app."
    }
    if ($unexpectedRuntimeFiles.Count -gt 0) {
        throw "Release staging contains runtime or credential files: $($unexpectedRuntimeFiles.FullName -join ', ')"
    }

    $privatePathPattern = '(?i)[A-Z]:\\Users\\(?!\[REDACTED\])[^\\\s"<>|]+\\'
    foreach ($file in @($stagedFiles | Where-Object { $_.Extension -in @(".ps1", ".psm1", ".json", ".md", ".html", ".vbs", ".bat", ".svg", ".cs", ".xaml", ".csproj") })) {
        $text = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
        if ($text -match $privatePathPattern) {
            throw "Release file contains a machine-specific user path: $($file.FullName)"
        }
    }

    if (Test-Path -LiteralPath $resolvedOutput -PathType Leaf) {
        Remove-Item -LiteralPath $resolvedOutput -Force
    }
    Compress-Archive -Path (Join-Path $stageRoot "*") `
        -DestinationPath $resolvedOutput -CompressionLevel Optimal

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($resolvedOutput)
    try {
        $entries = @($archive.Entries)
        $archiveNames = @($entries | ForEach-Object { $_.FullName -replace "/", "\" })
        $forbiddenEntries = @($archiveNames | Where-Object {
            $name = Split-Path -Leaf $_
            $name -in $runtimeFileNames -or $name -match '\.(?:log|lock|token|credentials|pfx|pem|key)$'
        })
        if ($forbiddenEntries.Count -gt 0) {
            throw "Release archive contains forbidden files: $($forbiddenEntries -join ', ')"
        }
        $unexpectedEntries = @($archiveNames | Where-Object { $_ -notin $allowList })
        if ($unexpectedEntries.Count -gt 0) {
            throw "Release archive contains entries outside the allowlist: $($unexpectedEntries -join ', ')"
        }
        foreach ($relativePath in $allowList) {
            if ($relativePath -notin $archiveNames) {
                throw "Release archive is missing allowlisted file: $relativePath"
            }
        }
        Write-Output "Archive: $resolvedOutput"
        Write-Output "Files: $($entries.Count)"
        Write-Output "Size: $((Get-Item -LiteralPath $resolvedOutput).Length) bytes"
        $archiveNames | Sort-Object
    }
    finally {
        $archive.Dispose()
    }
}
finally {
    if (Test-Path -LiteralPath $stageRoot -PathType Container) {
        Remove-Item -LiteralPath $stageRoot -Recurse -Force
    }
}
