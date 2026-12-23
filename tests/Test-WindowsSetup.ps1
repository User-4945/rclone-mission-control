[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$RcloneExecutable,
    [string]$ExpectedDetectedRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$PreviousConfig = $env:RCLONE_CONFIG
$PreviousEncoding = [Console]::OutputEncoding
$FixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) `
    ("Rclone Mission Control GUI 设置 " + [Guid]::NewGuid().ToString("N"))
$InstallRoot = Join-Path $FixtureRoot "Rclone install with spaces"
$ConfigRoot = Join-Path $FixtureRoot "synthetic config"
$ProgramsRoot = Join-Path $FixtureRoot "Start Menu Programs"
$StartupRoot = Join-Path $FixtureRoot "Startup"
$DataRoot = Join-Path $FixtureRoot "synthetic data"
$ConfigPath = Join-Path $ConfigRoot "rclone.conf"
$SetupScript = Join-Path $ProjectRoot "MissionControlSetup.ps1"
$PowerShellExecutable = (Get-Command powershell.exe -ErrorAction Stop).Source
. (Join-Path $ProjectRoot "rclone-common.ps1")

function Assert-True {
    param([Parameter(Mandatory)][object]$Condition, [Parameter(Mandatory)][string]$Message)
    if (-not [bool]$Condition) {
        throw $Message
    }
}

function Invoke-SetupAutomation {
    param([Parameter(Mandatory)][string]$SelectionsPath)

    try {
        $output = @(
            & $SetupScript `
                -Automation `
                -SourcePath $ProjectRoot `
                -RcloneInstallPath $InstallRoot `
                -SelectionsPath $SelectionsPath `
                -StartMenuProgramsPath $ProgramsRoot `
                -StartupDirectory $StartupRoot `
                -PreferredRcloneRoot $InstallRoot `
                -CreateStartMenuShortcut `
                -RegisterStartup
        )
    }
    catch {
        throw "Setup automation failed: $($_.Exception.Message) $($_.ScriptStackTrace)"
    }
    $jsonLine = @($output | Where-Object { $_ -is [string] -and $_.TrimStart().StartsWith("{") } |
        Select-Object -Last 1)
    if ($jsonLine.Count -ne 1) {
        throw "Setup automation did not return its result object."
    }
    return ($jsonLine[0] | ConvertFrom-Json -ErrorAction Stop)
}

function Invoke-SetupUiSmokeTest {
    param(
        [string]$PreferredRoot = $InstallRoot,
        [switch]$OmitSourcePath
    )

    $arguments = @(
        "-NoLogo", "-NoProfile", "-STA", "-ExecutionPolicy", "Bypass",
        "-File", $SetupScript
    )
    if (-not $OmitSourcePath) {
        $arguments += @("-SourcePath", $ProjectRoot)
    }
    $arguments += @("-PreferredRcloneRoot", $PreferredRoot, "-UiSmokeTest")
    $output = @(
        & $PowerShellExecutable @arguments
    )
    if ($LASTEXITCODE -ne 0) {
        throw "The WinForms setup window could not be initialized."
    }
    $jsonLine = @($output | Where-Object { $_ -is [string] -and $_.TrimStart().StartsWith("{") } |
        Select-Object -Last 1)
    if ($jsonLine.Count -ne 1) {
        throw "The WinForms smoke test did not return its form state."
    }
    return ($jsonLine[0] | ConvertFrom-Json -ErrorAction Stop)
}

try {
    New-Item -Path $FixtureRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $InstallRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $ConfigRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $ProgramsRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $StartupRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $DataRoot -ItemType Directory -Force | Out-Null
    $fakeDotNetRoot = Join-Path $FixtureRoot "fake dotnet"
    $fakeDotNetDesktopRuntime = Join-Path $fakeDotNetRoot "shared\Microsoft.WindowsDesktop.App\10.0.0"
    $fakeWebViewRoot = Join-Path $FixtureRoot "fake WebView2\Application\120.0.0.0"
    New-Item -Path $fakeDotNetDesktopRuntime -ItemType Directory -Force | Out-Null
    New-Item -Path $fakeWebViewRoot -ItemType Directory -Force | Out-Null
    [System.IO.File]::WriteAllText(
        (Join-Path $fakeWebViewRoot "msedgewebview2.exe"),
        "",
        [System.Text.Encoding]::ASCII
    )
    $simulatedDesktopRuntime = Get-MissionControlDesktopRuntimeStatus `
        -DotNetRoot $fakeDotNetRoot `
        -WebViewRuntimeRoots @((Split-Path -Parent $fakeWebViewRoot))
    Assert-True $simulatedDesktopRuntime.Ready `
        "The desktop prerequisite check should recognize synthetic .NET and WebView2 runtimes."
    $missingDesktopRuntime = Get-MissionControlDesktopRuntimeStatus `
        -DotNetRoot (Join-Path $FixtureRoot "missing dotnet") `
        -WebViewRuntimeRoots @((Join-Path $FixtureRoot "missing webview")) `
        -SkipRegistryProbe
    Assert-True (-not $missingDesktopRuntime.Ready -and $missingDesktopRuntime.Missing.Count -eq 2) `
        "Missing desktop prerequisites should be reported separately."
    Write-Output "PASS: desktop prerequisite detection with isolated runtime fixtures"

    Copy-Item -LiteralPath $RcloneExecutable -Destination (Join-Path $InstallRoot "rclone.exe")
    [System.IO.File]::WriteAllText($ConfigPath, "", [System.Text.UTF8Encoding]::new($false))
    $env:RCLONE_CONFIG = $ConfigPath
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

    $fixtureRclone = Join-Path $InstallRoot "rclone.exe"
    $emptyUiState = Invoke-SetupUiSmokeTest -OmitSourcePath
    Assert-True ($emptyUiState.SourceRoot -ceq $ProjectRoot) `
        "Omitting SourcePath must resolve the script's containing directory."
    Assert-True (@($emptyUiState.RemoteNames).Count -eq 0 -and $emptyUiState.ApplyEnabled) `
        "An empty remote inventory must still allow monitoring-only installation. Setup reported: $($emptyUiState.StatusText)"
    Write-Output "PASS: omitted SourcePath resolves correctly and empty inventory permits installation"

    $invalidSourceOutputPath = Join-Path $FixtureRoot "invalid-source.stdout.txt"
    $invalidSourceErrorPath = Join-Path $FixtureRoot "invalid-source.stderr.txt"
    $invalidSourcePath = Join-Path $FixtureRoot "missing source directory"
    $invalidSourceProcess = Start-Process `
        -FilePath $PowerShellExecutable `
        -ArgumentList @(
            "-NoLogo", "-NoProfile", "-STA", "-ExecutionPolicy", "Bypass",
            "-File", "`"$SetupScript`"",
            "-SourcePath", "`"$invalidSourcePath`"",
            "-UiSmokeTest"
        ) `
        -PassThru `
        -Wait `
        -NoNewWindow `
        -RedirectStandardOutput $invalidSourceOutputPath `
        -RedirectStandardError $invalidSourceErrorPath
    $invalidSourceOutput = @(
        [System.IO.File]::ReadAllText($invalidSourceOutputPath),
        [System.IO.File]::ReadAllText($invalidSourceErrorPath)
    )
    $invalidSourceExitCode = $invalidSourceProcess.ExitCode
    Assert-True ($invalidSourceExitCode -ne 0 -and
        ($invalidSourceOutput -join "`n") -match "Invalid Mission Control source directory") `
        "An invalid explicit SourcePath must fail with a clear error."
    Write-Output "PASS: invalid explicit SourcePath reports a clear nonzero failure"

    foreach ($remoteName in @("Archive Europe", "München Drive")) {
        $output = @(& $fixtureRclone --config $ConfigPath config create `
            $remoteName alias "remote=$DataRoot" 2>&1)
        if ($LASTEXITCODE -ne 0) {
            throw "Could not create fixture remote '$remoteName': $($output -join ' ')"
        }
    }

    $inventory = Get-WindowsDriveLetterInventory
    $freeDrives = @(81..90 | ForEach-Object {
        $drive = "$([char]$_):"
        if (-not $inventory.ContainsKey($drive)) { $drive }
    })
    if ($freeDrives.Count -lt 2) {
        throw "The setup test needs two unoccupied drive letters between Q: and Z:."
    }
    $firstDrive = $freeDrives[0]
    $secondDrive = $freeDrives[1]

    $defaultCheck = Invoke-SetupUiSmokeTest -PreferredRoot "C:\Rclone"
    Assert-True ($defaultCheck.WindowTitle -eq "Rclone Mission Control Setup") `
        "The setup window title is incorrect."
    Assert-True ($defaultCheck.ShortcutCheckedByDefault -eq $true) `
        "Create Start menu shortcut must be enabled by default."
    Assert-True ($defaultCheck.StartupCheckedByDefault -eq $true) `
        "Start Mission Control at sign-in must be enabled by default."
    Assert-True (@($defaultCheck.ControlNames) -contains "BrowseRcloneFolder") `
        "The setup window must provide a folder browser."
    Assert-True (@($defaultCheck.ControlNames) -contains "OpenRcloneConfig") `
        "The setup window must provide Open rclone config."
    Assert-True (@($defaultCheck.ControlNames) -contains "RefreshRemotes") `
        "The setup window must provide Refresh remotes."
    Assert-True (@($defaultCheck.ControlNames) -contains "DesktopPrerequisites") `
        "The setup window must explain desktop runtime requirements."
    if ($ExpectedDetectedRoot) {
        $expected = (Resolve-Path -LiteralPath $ExpectedDetectedRoot -ErrorAction Stop).ProviderPath
        Assert-True ($defaultCheck.DefaultPreselectedPath -ceq $expected) `
            "Expected setup to detect '$expected', got '$($defaultCheck.DefaultPreselectedPath)'."
        Write-Output "PASS: default discovery selected exactly $expected"
    }

    $emptyInstallRoot = Join-Path $FixtureRoot "empty installation directory"
    New-Item -ItemType Directory -Path $emptyInstallRoot | Out-Null
    $missing = Invoke-SetupUiSmokeTest -PreferredRoot $emptyInstallRoot
    Assert-True ($null -eq $missing.DefaultPreselectedPath -and -not $missing.ApplyEnabled) `
        "Setup must leave the installation unselected and disable Apply when no valid executable exists."
    Write-Output "PASS: missing installation leaves setup unselected and Apply disabled"
    Write-Output "PASS: WinForms setup window controls and default shortcut selection"

    $selectedRootCheck = Invoke-SetupUiSmokeTest
    Assert-True ($selectedRootCheck.DefaultPreselectedPath -ceq $InstallRoot) `
        "A valid preferred Rclone folder must be preselected."
    Assert-True (@($selectedRootCheck.RemoteNames) -ccontains "Archive Europe" -and
        @($selectedRootCheck.RemoteNames) -ccontains "München Drive") `
        "The setup inventory must preserve exact remote names."
    Assert-True (@($selectedRootCheck.DriveChoices[0].Choices) -contains "Monitoring only") `
        "Each remote must offer monitoring-only mode. Status: $($selectedRootCheck.StatusText). Choices: $($selectedRootCheck.DriveChoices | ConvertTo-Json -Depth 6 -Compress)"
    Assert-True (@($selectedRootCheck.DriveChoices | Where-Object { $_.AutoMount }).Count -eq 0) `
        "AutoMount must remain opt-in for every remote on a clean setup."
    foreach ($remoteRow in @($selectedRootCheck.DriveChoices)) {
        foreach ($occupiedDrive in $inventory.Keys) {
            if ($remoteRow.Selected -ne $occupiedDrive) {
                Assert-True (@($remoteRow.Choices) -notcontains $occupiedDrive) `
                    "Occupied drive $occupiedDrive must be unavailable in the dropdown."
            }
        }
    }
    Write-Output "PASS: preferred folder validation, exact discovery, and disabled occupied letters"

    $selectionsPath = Join-Path $FixtureRoot "selections.json"
    [System.IO.File]::WriteAllText(
        $selectionsPath,
        (@{
            "Archive Europe" = $firstDrive
            "München Drive" = "Monitoring only"
        } | ConvertTo-Json -Depth 4),
        [System.Text.UTF8Encoding]::new($false)
    )
    $firstApply = Invoke-SetupAutomation -SelectionsPath $selectionsPath
    $shortcutPath = Join-Path $ProgramsRoot "Rclone Mission Control.lnk"
    Assert-True ($firstApply.ShortcutPath -ceq $shortcutPath) `
        "Setup did not create the expected per-user Start Menu shortcut."
    Assert-True (Test-Path -LiteralPath $shortcutPath -PathType Leaf) `
        "The Start Menu shortcut file was not created."
    $shortcutProperties = [MissionControl.ShellLink]::Read($shortcutPath)
    Assert-True ($shortcutProperties[0] -ceq (Join-Path $InstallRoot "MissionControl.Desktop.exe")) `
        "The shortcut target is not the installed desktop application."
    Assert-True ($shortcutProperties[1] -ceq $InstallRoot) `
        "The shortcut working directory is incorrect."
    Assert-True ($shortcutProperties[2] -ceq (Join-Path $InstallRoot "mission-control.ico")) `
        "The shortcut does not use the Mission Control radar icon."
    $startupShortcutPath = Join-Path $StartupRoot "Rclone Mission Control.lnk"
    Assert-True ($firstApply.StartupRegistered -and
        (Test-Path -LiteralPath $startupShortcutPath -PathType Leaf)) `
        "Setup did not register Mission Control in the disposable Startup Apps folder."
    $startupStatus = & (Join-Path $InstallRoot "Set-MissionControlStartup.ps1") `
        -Action Status -StartupDirectory $StartupRoot
    Assert-True ($startupStatus.Enabled -and
        [IO.Path]::GetFileName($startupStatus.Target) -ieq "wscript.exe" -and
        $startupStatus.Arguments -match '(?i)start-signin-hidden\.vbs' -and
        $startupStatus.Arguments -match '(?:^|\s)-LaunchDesktop(?:\s|$)' -and
        $startupStatus.Arguments -notmatch '(?:^|\s)-MountDrives(?:\s|$)') `
        "Setup did not create the expected owned desktop-only Startup Apps entry."

    $savedConfiguration = Get-Content -LiteralPath (Join-Path $InstallRoot "mounts.json") `
        -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    Assert-True (@($savedConfiguration.mounts | Where-Object {
        $_.remote -ceq "Archive Europe" -and $_.drive -ceq $firstDrive
    }).Count -eq 1) "Setup did not save the selected drive letter."
    Assert-True (@($savedConfiguration.mounts | Where-Object {
        $_.remote -ceq "München Drive"
    }).Count -eq 0) "Monitoring-only selection must not create a mount mapping."
    Write-Output "PASS: drive preferences saved, Startup Apps registered, and shortcuts verified"

    $savedUiState = Invoke-SetupUiSmokeTest
    $savedRow = @($savedUiState.DriveChoices | Where-Object { $_.Remote -ceq "Archive Europe" })
    $otherRow = @($savedUiState.DriveChoices | Where-Object { $_.Remote -ceq "München Drive" })
    Assert-True ($savedRow.Count -eq 1 -and $savedRow[0].Selected -ceq $firstDrive) `
        "The existing mapping was not preselected for its remote."
    Assert-True ($otherRow.Count -eq 1 -and @($otherRow[0].Choices) -notcontains $firstDrive) `
        "A drive selected by another remote must be unavailable in this dropdown."

    $occupiedExistingDrive = $env:SystemDrive.TrimEnd(":").ToUpperInvariant() + ":"
    [System.IO.File]::WriteAllText(
        (Join-Path $InstallRoot "mounts.json"),
        (@{ mounts = @(@{ remote = "Archive Europe"; drive = $occupiedExistingDrive }) } |
            ConvertTo-Json -Depth 5),
        [System.Text.UTF8Encoding]::new($false)
    )
    $occupiedSavedUiState = Invoke-SetupUiSmokeTest
    $occupiedSavedRow = @($occupiedSavedUiState.DriveChoices |
        Where-Object { $_.Remote -ceq "Archive Europe" })
    $occupiedOtherRow = @($occupiedSavedUiState.DriveChoices |
        Where-Object { $_.Remote -ceq "München Drive" })
    Assert-True ($occupiedSavedRow.Count -eq 1 -and
        $occupiedSavedRow[0].Selected -ceq $occupiedExistingDrive -and
        @($occupiedSavedRow[0].Choices) -contains $occupiedExistingDrive) `
        "A verified existing mapping must be able to keep its occupied letter."
    Assert-True ($occupiedOtherRow.Count -eq 1 -and
        @($occupiedOtherRow[0].Choices) -notcontains $occupiedExistingDrive) `
        "The occupied existing mapping must remain unavailable to other remotes."
    [System.IO.File]::WriteAllText(
        $selectionsPath,
        (@{
            "Archive Europe" = $occupiedExistingDrive
            "München Drive" = "Monitoring only"
        } | ConvertTo-Json -Depth 4),
        [System.Text.UTF8Encoding]::new($false)
    )
    $occupiedApply = Invoke-SetupAutomation -SelectionsPath $selectionsPath
    Assert-True ($occupiedApply.MountCount -eq 1) `
        "Reapplying a verified existing mapping should retain its occupied letter."
    Write-Output "PASS: existing verified mapping can retain its own occupied letter"

    [System.IO.File]::WriteAllText(
        $selectionsPath,
        (@{
            "Archive Europe" = $secondDrive
            "München Drive" = "Monitoring only"
        } | ConvertTo-Json -Depth 4),
        [System.Text.UTF8Encoding]::new($false)
    )
    $secondApply = Invoke-SetupAutomation -SelectionsPath $selectionsPath
    Assert-True ($secondApply.ShortcutPath -ceq $shortcutPath) `
        "Reinstall must update the existing Start Menu shortcut in place."
    $savedAgain = Get-Content -LiteralPath (Join-Path $InstallRoot "mounts.json") `
        -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    Assert-True (@($savedAgain.mounts | Where-Object {
        $_.remote -ceq "Archive Europe" -and $_.drive -ceq $secondDrive
    }).Count -eq 1) "Reinstall did not save the changed drive selection."
    Write-Output "PASS: reinstall updates the existing shortcut and drive preference"

    $defaultRootExecutable = Test-Path -LiteralPath "C:\Rclone\rclone.exe" -PathType Leaf
    if ($defaultRootExecutable) {
        Write-Output "PASS: C:\Rclone contains a candidate default executable on this host"
    }
    else {
        Write-Output "NOTICE: C:\Rclone\rclone.exe is absent on this host; preferred-folder detection was tested with the isolated install."
    }
}
finally {
    [Console]::OutputEncoding = $PreviousEncoding
    if ($PreviousConfig) {
        $env:RCLONE_CONFIG = $PreviousConfig
    }
    else {
        Remove-Item Env:RCLONE_CONFIG -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $FixtureRoot) {
        Remove-Item -LiteralPath $FixtureRoot -Recurse -Force
    }
}
