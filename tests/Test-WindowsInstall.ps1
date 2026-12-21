[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$RcloneExecutable,

    [switch]$KeepFixture
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$PreviousConfig = $env:RCLONE_CONFIG
$PreviousTrace = $env:RCLONE_MOCK_TRACE
$PreviousOutputEncoding = [Console]::OutputEncoding
$FixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) `
    ("Rclone Mission Control 安装验证 " + [Guid]::NewGuid().ToString("N"))
$InstallRoot = Join-Path $FixtureRoot "Rclone 安装 with spaces"
$ConfigRoot = Join-Path $FixtureRoot "synthetic config"
$SyntheticData = Join-Path $FixtureRoot "synthetic remote data"
$ConfigPath = Join-Path $ConfigRoot "rclone.conf"
$apiProcessId = $null
$schedulerProcessIds = @()
$port = $null
$TracePath = Join-Path $FixtureRoot "fixture-rclone.log"

function Assert-True {
    param(
        [Parameter(Mandatory)][object]$Condition,
        [Parameter(Mandatory)][string]$Message
    )
    if (-not [bool]$Condition) {
        throw $Message
    }
}

function Invoke-RcloneConfigCommand {
    param([Parameter(Mandatory)][string[]]$Arguments)

    $output = @(& (Join-Path $InstallRoot "rclone.exe") --config $ConfigPath @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "Fixture Rclone command failed ($LASTEXITCODE): $($output -join [Environment]::NewLine)"
    }
}

function Get-FixtureApiProcess {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][int]$Port)

    $scriptPath = Join-Path $Root "start-api.ps1"
    foreach ($process in Get-CimInstance Win32_Process) {
        $commandLine = [string]$process.CommandLine
        $encodedCommandMatch = [regex]::Match($commandLine, "-EncodedCommand\s+(?<command>\S+)")
        if ($encodedCommandMatch.Success) {
            try {
                $commandLine += [System.Text.Encoding]::Unicode.GetString(
                    [Convert]::FromBase64String($encodedCommandMatch.Groups["command"].Value)
                )
            }
            catch {
                continue
            }
        }
        if ($commandLine.IndexOf($scriptPath, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -and
            $commandLine -match "(?<!\d)-Port\s+$Port(?!\d)") {
            return $process
        }
    }
    return $null
}

function Get-FixtureProcessTree {
    param([Parameter(Mandatory)][int]$RootProcessId)

    $allProcesses = @(Get-CimInstance Win32_Process)
    $pendingParentIds = [System.Collections.Generic.Queue[int]]::new()
    $pendingParentIds.Enqueue($RootProcessId)
    $descendants = [System.Collections.Generic.List[int]]::new()
    while ($pendingParentIds.Count -gt 0) {
        $parentId = $pendingParentIds.Dequeue()
        foreach ($child in $allProcesses | Where-Object { $_.ParentProcessId -eq $parentId }) {
            $childId = [int]$child.ProcessId
            if ($childId -notin $descendants) {
                $descendants.Add($childId)
                $pendingParentIds.Enqueue($childId)
            }
        }
    }
    return @($descendants)
}

function Remove-FixtureDirectory {
    param([Parameter(Mandatory)][string]$Path)

    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        if (-not (Test-Path -LiteralPath $Path)) {
            return
        }
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            return
        }
        catch {
            if ($attempt -eq 19) {
                throw
            }
            Start-Sleep -Milliseconds 250
        }
    }
}

try {
    New-Item -Path $FixtureRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $InstallRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $ConfigRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $SyntheticData -ItemType Directory -Force | Out-Null
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
    Copy-Item -LiteralPath $RcloneExecutable -Destination (Join-Path $InstallRoot "rclone.exe")
    [System.IO.File]::WriteAllText($ConfigPath, "", [System.Text.UTF8Encoding]::new($false))

    $installer = Join-Path $ProjectRoot "Install-MissionControl.ps1"
    & $installer -RcloneInstallPath $InstallRoot -SourcePath $ProjectRoot -Force
    $installedRclone = Join-Path $InstallRoot "rclone.exe"
    Assert-True (Test-Path -LiteralPath (Join-Path $InstallRoot "start-api.ps1") -PathType Leaf) `
        "Installer did not place the API beside rclone.exe."
    Assert-True (Test-Path -LiteralPath (Join-Path $InstallRoot "Start-MissionControl.bat") -PathType Leaf) `
        "Installer did not place the Windows launcher beside rclone.exe."
    Assert-True (Test-Path -LiteralPath (Join-Path $InstallRoot "MissionControlSetup.bat") -PathType Leaf) `
        "Installer did not place the WinForms setup launcher beside rclone.exe."
    Assert-True (Test-Path -LiteralPath (Join-Path $InstallRoot "MissionControlSetup.ps1") -PathType Leaf) `
        "Installer did not place the WinForms setup window beside rclone.exe."
    Assert-True (Test-Path -LiteralPath (Join-Path $InstallRoot "MissionControl.Desktop.exe") -PathType Leaf) `
        "Installer did not place the desktop application beside rclone.exe."
    Assert-True (Test-Path -LiteralPath (Join-Path $InstallRoot "mission-control.ico") -PathType Leaf) `
        "Installer did not place the Mission Control application icon."
    foreach ($complianceFile in @(
        "CODE_SIGNING_POLICY.md",
        "PRIVACY.md",
        "SECURITY.md",
        "THIRD-PARTY-NOTICES.md",
        "licenses\Microsoft.NET-Library-LICENSE.txt",
        "licenses\Microsoft.Web.WebView2-LICENSE.txt",
        "licenses\Microsoft.Web.WebView2-NOTICE.txt",
        "licenses\Microsoft.WindowsDesktop-THIRD-PARTY-NOTICES.txt"
    )) {
        Assert-True (Test-Path -LiteralPath (Join-Path $InstallRoot $complianceFile) -PathType Leaf) `
            "Installer did not place required policy or dependency notice '$complianceFile'."
    }
    Assert-True ((Get-FileHash -LiteralPath $installedRclone).Hash -eq
        (Get-FileHash -LiteralPath $RcloneExecutable).Hash) "Installer changed the existing Rclone executable."
    Assert-True ((Get-Content -LiteralPath (Join-Path $InstallRoot "mounts.json") -Raw |
        ConvertFrom-Json).mounts.Count -eq 0) "A clean install should default to monitoring without drive mounts."
    Write-Output "PASS: clean install beside existing rclone.exe in a Unicode/space-containing path"

    $env:RCLONE_CONFIG = $ConfigPath
    $env:RCLONE_MOCK_TRACE = $TracePath
    . (Join-Path $InstallRoot "rclone-common.ps1")
    $emptyRemotes = @(Get-ConfiguredRemotes -RcloneExecutable $installedRclone)
    Assert-True ($emptyRemotes.Count -eq 0) "An empty Rclone configuration should be distinct from discovery failure."
    Write-Output "PASS: empty remote inventory"

    Invoke-RcloneConfigCommand -Arguments @("config", "create", "Archive Europe", "alias", "remote=$SyntheticData")
    Invoke-RcloneConfigCommand -Arguments @("config", "create", "München Drive", "alias", "remote=$SyntheticData")
    $initialRemotes = @(Get-ConfiguredRemotes -RcloneExecutable $installedRclone)
    Assert-True ($initialRemotes.Count -eq 2) "Expected two local alias fixture remotes."
    Assert-True (($initialRemotes.Name -ccontains "Archive Europe") -and
        ($initialRemotes.Name -ccontains "München Drive")) "Names with spaces and Unicode must be exact."

    $driveConflictDetected = $false
    try {
        Assert-WindowsDriveLetterAvailable -Drive $env:SystemDrive
    }
    catch {
        $driveConflictDetected = $true
    }
    Assert-True $driveConflictDetected "Setup must reject an occupied Windows system drive."

    & (Join-Path $InstallRoot "check-rclone.ps1") -NoUi -ProjectRoot $InstallRoot | Out-Null
    $firstStatus = Get-Content -LiteralPath (Join-Path $InstallRoot "status.json") -Raw -Encoding UTF8 |
        ConvertFrom-Json -ErrorAction Stop
    Assert-True ($firstStatus.remotes.Count -eq 2) "The first check must discover both synthetic remotes."
    Assert-True (@($firstStatus.remotes | Where-Object { $_.name -ceq "München Drive" }).Count -eq 1) `
        "The health snapshot did not preserve the Unicode remote name."
    Assert-True (@($firstStatus.remotes | Where-Object { $_.mountStatus -eq "unassigned" }).Count -eq 2) `
        "Unmapped remotes should remain monitoring-only."
    Write-Output "PASS: exact Unicode/space discovery, first health check, and optional mount mappings"

    $settingsPath = Join-Path $InstallRoot "settings.json"
    $settings = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $settings | Add-Member -NotePropertyName installTestPreference -NotePropertyValue "preserve-settings"
    [System.IO.File]::WriteAllText($settingsPath, ($settings | ConvertTo-Json -Depth 10), [System.Text.UTF8Encoding]::new($false))
    $mountsPath = Join-Path $InstallRoot "mounts.json"
    [System.IO.File]::WriteAllText(
        $mountsPath,
        (@{ mounts = @(@{ remote = "Archive Europe"; drive = "Z:" }) } | ConvertTo-Json -Depth 5),
        [System.Text.UTF8Encoding]::new($false)
    )
    $sentinelStatus = '{"sentinel":"preserve-status"}'
    [System.IO.File]::WriteAllText(
        (Join-Path $InstallRoot "status.json"),
        $sentinelStatus,
        [System.Text.UTF8Encoding]::new($false)
    )
    & $installer -RcloneInstallPath $InstallRoot -SourcePath $ProjectRoot -Force
    $settingsAfterUpgrade = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $mountsAfterUpgrade = Get-Content -LiteralPath $mountsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($settingsAfterUpgrade.installTestPreference -eq "preserve-settings") `
        "Reinstall must preserve operator settings."
    Assert-True ($mountsAfterUpgrade.mounts[0].remote -ceq "Archive Europe" -and
        $mountsAfterUpgrade.mounts[0].drive -eq "Z:") "Reinstall must preserve mount preferences."
    Assert-True ((Get-Content -LiteralPath (Join-Path $InstallRoot "status.json") -Raw -Encoding UTF8) -eq
        $sentinelStatus) "Reinstall must preserve the status snapshot."
    Write-Output "PASS: reinstall preserves settings, mount preferences, status snapshot, and rclone.exe"

    Invoke-RcloneConfigCommand -Arguments @("config", "create", "New Remote Added", "alias", "remote=$SyntheticData")
    $afterAdd = @(Get-ConfiguredRemotes -RcloneExecutable $installedRclone)
    Assert-True ($afterAdd.Count -eq 3 -and ($afterAdd.Name -ccontains "New Remote Added")) `
        "A newly added remote must appear at the next inventory refresh."
    Write-Output "PASS: discovery sees a newly added remote"

    $port = Get-Random -Minimum 30000 -Maximum 45000
    & (Join-Path $InstallRoot "Start-MissionControl.ps1") -Port $port -NoBrowser
    $baseUri = "http://localhost:$port"
    $favicon = Invoke-WebRequest -Uri "$baseUri/favicon.svg" -TimeoutSec 10 -UseBasicParsing
    Assert-True ($favicon.StatusCode -eq 200) "Installed API did not serve its favicon."
    Assert-True ($favicon.Headers["Content-Type"] -like "image/svg+xml*") `
        "Installed API favicon content type is not SVG."

    $apiStatus = $null
    for ($attempt = 0; $attempt -lt 60 -and
        (-not (Get-ObjectPropertyValue -InputObject $apiStatus -Name "checkedAt")); $attempt++) {
        Start-Sleep -Milliseconds 500
        $apiStatus = Invoke-RestMethod -Uri "$baseUri/status" -TimeoutSec 5
    }
    Assert-True ([bool](Get-ObjectPropertyValue -InputObject $apiStatus -Name "checkedAt")) `
        "The launched API did not complete its first health check."
    $apiRemoteNames = @($apiStatus.remotes | ForEach-Object { [string]$_.name })
    Assert-True (($apiRemoteNames -ccontains "München Drive") -and
        ($apiRemoteNames -ccontains "New Remote Added")) `
        "The installed dashboard API did not refresh the exact remote inventory. Returned: $($apiRemoteNames -join ' | ')"

    $serverProcess = Get-FixtureApiProcess -Root $InstallRoot -Port $port
    if ($serverProcess) {
        $apiProcessId = [int]$serverProcess.ProcessId
        $schedulerProcessIds = @(
            Get-CimInstance Win32_Process |
                Where-Object { $_.ParentProcessId -eq $apiProcessId } |
                ForEach-Object { [int]$_.ProcessId }
        )
    }
    Write-Output "PASS: installed Windows launcher, localhost API, first check, and SVG favicon"

    $desktopProcess = Start-Process -FilePath (Join-Path $InstallRoot "MissionControl.Desktop.exe") `
        -ArgumentList @("--api-check", "--port", "$port") `
        -WorkingDirectory $InstallRoot `
        -WindowStyle Hidden `
        -PassThru -Wait
    Assert-True ($desktopProcess.ExitCode -eq 0) `
        "The desktop shell did not reuse the running Mission Control API (exit $($desktopProcess.ExitCode))."
    $serverAfterReuse = Get-FixtureApiProcess -Root $InstallRoot -Port $port
    Assert-True ($serverAfterReuse -and [int]$serverAfterReuse.ProcessId -eq $apiProcessId) `
        "API reuse must keep the original fixture server process."
    Write-Output "PASS: desktop startup reuses the already-running API"

    $externalRoot = Join-Path $FixtureRoot "independent desktop fixture"
    New-Item -Path $externalRoot -ItemType Directory -Force | Out-Null
    foreach ($requiredFile in @("MissionControl.Desktop.exe", "Start-MissionControl.ps1", "rclone-common.ps1", "start-api.ps1")) {
        Copy-Item -LiteralPath (Join-Path $InstallRoot $requiredFile) -Destination (Join-Path $externalRoot $requiredFile)
    }
    [System.IO.File]::WriteAllText(
        (Join-Path $externalRoot "settings.json"),
        (@{ rcloneExecutable = $installedRclone } | ConvertTo-Json),
        [System.Text.UTF8Encoding]::new($false)
    )
    $externalSucceeded = $true
    $externalError = ""
    try {
        & (Join-Path $externalRoot "Start-MissionControl.ps1") -NoBrowser -Port $port | Out-Null
    }
    catch {
        $externalSucceeded = $false
        $externalError = $_.Exception.Message
    }
    Assert-True $externalSucceeded `
        "An independent installation must use its configured external Rclone executable. $externalError"
    Write-Output "PASS: independent launcher uses its configured external Rclone executable"

    [System.IO.File]::WriteAllText(
        (Join-Path $externalRoot "settings.json"),
        (@{ rcloneExecutable = (Join-Path $externalRoot "missing-rclone.exe") } | ConvertTo-Json),
        [System.Text.UTF8Encoding]::new($false)
    )
    $missingFailedClearly = $false
    try {
        & (Join-Path $externalRoot "Start-MissionControl.ps1") -NoBrowser -Port $port | Out-Null
    }
    catch {
        $missingFailedClearly = $_.Exception.Message -match "configured Rclone executable could not be found"
    }
    Assert-True $missingFailedClearly `
        "The launcher must fail clearly when the configured external Rclone executable is missing."
    Write-Output "PASS: missing configured external Rclone is reported clearly"

    Write-Output "RCLONE_VERSION=$((& $installedRclone version | Select-Object -First 1))"
    Write-Output "FIXTURE_ROOT=$FixtureRoot"
    Write-Output "API_URL=$baseUri"
    if ($KeepFixture) {
        Write-Output "FIXTURE_PRESERVED=1"
        $apiProcessId = $null
        $schedulerProcessIds = @()
    }
    else {
        Write-Output "FIXTURE_PRESERVED=0"
    }
}
finally {
    [Console]::OutputEncoding = $PreviousOutputEncoding
    if ($PreviousConfig) {
        $env:RCLONE_CONFIG = $PreviousConfig
    }
    else {
        Remove-Item Env:RCLONE_CONFIG -ErrorAction SilentlyContinue
    }
    if ($PreviousTrace) {
        $env:RCLONE_MOCK_TRACE = $PreviousTrace
    }
    else {
        Remove-Item Env:RCLONE_MOCK_TRACE -ErrorAction SilentlyContinue
    }
    if (-not $KeepFixture -and -not $apiProcessId -and $port -and (Test-Path -LiteralPath $InstallRoot)) {
        $serverProcess = Get-FixtureApiProcess -Root $InstallRoot -Port $port
        if ($serverProcess) {
            $apiProcessId = [int]$serverProcess.ProcessId
            $schedulerProcessIds = @(
                Get-CimInstance Win32_Process |
                    Where-Object { $_.ParentProcessId -eq $apiProcessId } |
                    ForEach-Object { [int]$_.ProcessId }
            )
        }
    }
    if ($apiProcessId) {
        $processTreeIds = @(Get-FixtureProcessTree -RootProcessId $apiProcessId)
        foreach ($processId in @($processTreeIds + $schedulerProcessIds | Select-Object -Unique)) {
            Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue
        }
        Stop-Process -Id $apiProcessId -Force -ErrorAction SilentlyContinue
        foreach ($processId in @($processTreeIds + $schedulerProcessIds + $apiProcessId | Select-Object -Unique)) {
            try {
                Wait-Process -Id $processId -Timeout 5 -ErrorAction SilentlyContinue
            }
            catch {
            }
        }
    }
    if (-not $KeepFixture -and (Test-Path -LiteralPath $FixtureRoot)) {
        Remove-FixtureDirectory -Path $FixtureRoot
    }
}
