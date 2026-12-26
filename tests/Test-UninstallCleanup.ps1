[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$RcloneExecutable
)

$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
$expectedVersion = [IO.File]::ReadAllText(
    (Join-Path $projectRoot "version.txt"),
    [Text.Encoding]::UTF8
).Trim()
$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ("MissionControl-Uninstall-设置-" + [guid]::NewGuid())
$rcloneRoot = Join-Path $fixtureRoot "Rclone source"
$appRoot = Join-Path $fixtureRoot "Mission Control app"
$programsRoot = Join-Path $fixtureRoot "Start Menu"
$startupRoot = Join-Path $fixtureRoot "Startup"
$configPath = Join-Path $fixtureRoot "rclone.conf"
$selectionsPath = Join-Path $fixtureRoot "selections.json"
$previousConfig = $env:RCLONE_CONFIG

try {
    foreach ($directory in @($rcloneRoot, $programsRoot, $startupRoot)) {
        [void][IO.Directory]::CreateDirectory($directory)
    }
    Copy-Item -LiteralPath $RcloneExecutable -Destination (Join-Path $rcloneRoot "rclone.exe")
    $rcloneHash = (Get-FileHash -LiteralPath (Join-Path $rcloneRoot "rclone.exe")).Hash
    [IO.File]::WriteAllText($configPath, "", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($selectionsPath, "{}", [Text.UTF8Encoding]::new($false))
    $env:RCLONE_CONFIG = $configPath

    $output = @(& (Join-Path $projectRoot "MissionControlSetup.ps1") `
        -Automation `
        -SourcePath $projectRoot `
        -RcloneInstallPath $rcloneRoot `
        -ApplicationDirectory $appRoot `
        -SelectionsPath $selectionsPath `
        -StartMenuProgramsPath $programsRoot `
        -StartupDirectory $startupRoot `
        -CreateStartMenuShortcut `
        -RegisterStartup)
    $jsonLine = @($output | Where-Object { $_ -is [string] -and $_.TrimStart().StartsWith("{") } |
        Select-Object -Last 1)
    if ($jsonLine.Count -ne 1) { throw "Disposable setup did not return its result." }
    $result = $jsonLine[0] | ConvertFrom-Json
    if (-not $result.StartupRegistered -or
        -not (Test-Path -LiteralPath (Join-Path $startupRoot "Rclone Mission Control.lnk")) -or
        -not (Test-Path -LiteralPath (Join-Path $programsRoot "Rclone Mission Control.lnk"))) {
        throw "Disposable setup did not create both owned shortcuts."
    }
    $installManifest = Get-Content -LiteralPath (Join-Path $appRoot "mission-control-install.json") `
        -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    if ($installManifest.product -cne "Rclone Mission Control" -or
        $installManifest.version -cne $expectedVersion) {
        throw "The independent install manifest does not identify v$expectedVersion."
    }

    & (Join-Path $appRoot "Uninstall-MissionControl.ps1") `
        -StartupDirectory $startupRoot -ProgramsPath $programsRoot -Confirm:$false

    if (Test-Path -LiteralPath (Join-Path $appRoot "MissionControl.Desktop.exe")) {
        throw "Uninstall kept a verified Mission Control application file."
    }
    if (-not (Test-Path -LiteralPath (Join-Path $appRoot "settings.json")) -or
        -not (Test-Path -LiteralPath (Join-Path $appRoot "mounts.json"))) {
        throw "Uninstall removed user settings or mount preferences."
    }
    if ((Test-Path -LiteralPath (Join-Path $startupRoot "Rclone Mission Control.lnk")) -or
        (Test-Path -LiteralPath (Join-Path $programsRoot "Rclone Mission Control.lnk"))) {
        throw "Uninstall kept an owned shortcut."
    }
    if ((Get-FileHash -LiteralPath (Join-Path $rcloneRoot "rclone.exe")).Hash -ne $rcloneHash) {
        throw "Uninstall changed the separate Rclone executable."
    }

    "PASS: independent uninstall removes only verified app files and owned shortcuts while preserving preferences and Rclone."
}
finally {
    $env:RCLONE_CONFIG = $previousConfig
    if (Test-Path -LiteralPath $fixtureRoot -PathType Container) {
        [IO.Directory]::Delete($fixtureRoot, $true)
    }
}
