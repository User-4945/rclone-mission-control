[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
$TemporaryRoot = Join-Path ([System.IO.Path]::GetTempPath()) "RcloneMissionControl-tests-$([Guid]::NewGuid().ToString('N'))"
$PreviousTrace = $env:RCLONE_MOCK_TRACE
$PreviousGate = $env:RCLONE_MOCK_GATE
$TraceFile = Join-Path $TemporaryRoot "rclone-calls.log"

function Assert-True {
    param(
        [Parameter(Mandatory)]
        [object]$Condition,

        [Parameter(Mandatory)]
        [string]$Message
    )
    $passed = if ($Condition -is [array]) {
        $Condition.Count -eq 1 -and [bool]$Condition[0]
    }
    else {
        [bool]$Condition
    }
    if (-not $passed) {
        throw $Message
    }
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

function New-FixtureProject {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [string[]]$RemoteNames = @("Archive", "Drive A"),

        [string]$Scenario = "normal"
    )

    New-Item -Path $Path -ItemType Directory -Force | Out-Null
    foreach ($file in @(
        "rclone-common.ps1",
        "mount-preferences.ps1",
        "check-rclone.ps1",
        "start-api.ps1",
        "Set-MissionControlStartup.ps1",
        "Invoke-MissionControlSignIn.ps1",
        "start-signin-hidden.vbs",
        "mission-control.ico",
        "mount-clouds.ps1",
        "oauth-repair.ps1",
        "oauth-reconnect.ps1",
        "dashboard.html",
        "favicon.svg",
        "run-clouds-hidden.vbs"
    )) {
        Copy-Item -LiteralPath (Join-Path $ProjectRoot $file) -Destination (Join-Path $Path $file)
    }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "fixtures\mock-rclone.cmd") `
        -Destination (Join-Path $Path "mock-rclone.cmd")
    [System.IO.File]::WriteAllLines(
        (Join-Path $Path "remotes.txt"),
        $RemoteNames,
        [System.Text.Encoding]::ASCII
    )
    [System.IO.File]::WriteAllText(
        (Join-Path $Path "scenario.txt"),
        $Scenario,
        [System.Text.Encoding]::ASCII
    )
    [System.IO.File]::WriteAllText(
        (Join-Path $Path "settings.json"),
        (@{
            rcloneExecutable = "mock-rclone.cmd"
            logDirectory = "logs"
            unattendedRecovery = $false
            mountOptions = @()
        } | ConvertTo-Json -Depth 4),
        [System.Text.Encoding]::UTF8
    )
    [System.IO.File]::WriteAllText(
        (Join-Path $Path "mounts.json"),
        '{"mounts":[]}',
        [System.Text.Encoding]::ASCII
    )
}

function Invoke-FixtureHealthCheck {
    param([Parameter(Mandatory)][string]$Path)
    & (Join-Path $Path "check-rclone.ps1") -NoUi -ProjectRoot $Path | Out-Null
    return (Get-Content -LiteralPath (Join-Path $Path "status.json") -Raw -Encoding UTF8 |
        ConvertFrom-Json -ErrorAction Stop)
}

function Get-HttpStatus {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [string]$Method = "GET",
        [string]$ContentType,
        [string]$Body
    )

    $requestParameters = @{
        Uri = $Uri
        Method = $Method
        TimeoutSec = 10
        UseBasicParsing = $true
    }
    if ($ContentType) {
        $requestParameters.ContentType = $ContentType
    }
    if ($PSBoundParameters.ContainsKey("Body")) {
        $requestParameters.Body = $Body
    }

    try {
        $response = Invoke-WebRequest @requestParameters
        return [int]$response.StatusCode
    }
    catch {
        $responseProperty = $_.Exception.PSObject.Properties["Response"]
        if ($responseProperty -and $responseProperty.Value) {
            return [int]$responseProperty.Value.StatusCode
        }
        throw
    }
}

try {
    New-Item -Path $TemporaryRoot -ItemType Directory -Force | Out-Null
    $env:RCLONE_MOCK_TRACE = $TraceFile
    . (Join-Path $ProjectRoot "rclone-common.ps1")

    $recoveryStatus = [pscustomobject]@{
        remotes = @(
            [pscustomobject]@{
                name = "Drive A"
                status = "Healthy"
                accessStatus = "available"
                mounted = $false
                mountStatus = "unassigned"
            }
        )
    }
    Assert-True (Test-RemoteRecoveryOutcome -Status $recoveryStatus -RemoteName "Drive A" -ExpectedOutcome Access) `
        "Expected access recovery verification to pass."
    Assert-True (-not (Test-RemoteRecoveryOutcome -Status $recoveryStatus -RemoteName "drive a" -ExpectedOutcome Access)) `
        "Recovery target matching must be exact and case-sensitive."
    Assert-True (-not (Test-RemoteRecoveryOutcome -Status $recoveryStatus -RemoteName "Drive A" -ExpectedOutcome Mount)) `
        "Mount recovery verification must require an explicit drive mount."
    Write-Output "PASS: fixture recovery verification"

    $launcherPath = Join-Path $ProjectRoot "oauth-repair.vbs"
    $launcherText = Get-Content -LiteralPath $launcherPath -Raw
    $bundledOAuthScript = Join-Path (Split-Path -Parent $launcherPath) "oauth-repair.ps1"
    Assert-True (Test-Path -LiteralPath $bundledOAuthScript -PathType Leaf) `
        "The OAuth launcher must resolve to the bundled sibling script."
    Assert-True ($launcherText -match 'BuildPath\(fso\.GetParentFolderName\(WScript\.ScriptFullName\),\s*"oauth-repair\.ps1"\)') `
        "The OAuth launcher must build its script path from its own directory."
    Write-Output "PASS: OAuth launcher resolves its bundled script"

    $oauthFixture = Join-Path $TemporaryRoot "oauth-fixture"
    New-FixtureProject -Path $oauthFixture -RemoteNames @("Drive A")
    & (Join-Path $oauthFixture "oauth-reconnect.ps1") -RemoteName "Drive A" -ProjectRoot $oauthFixture
    $oauthState = Get-Content -LiteralPath (Join-Path $oauthFixture "recovery-state.json") -Raw |
        ConvertFrom-Json -ErrorAction Stop
    $oauthTrace = Get-Content -LiteralPath $TraceFile -Raw
    Assert-True ($oauthState.state -eq "recovered") "Fixture OAuth recovery should complete only after verification."
    Assert-True ($oauthState.completedRemotes.Count -eq 1 -and $oauthState.completedRemotes[0] -ceq "Drive A") `
        "OAuth recovery must preserve and verify the exact remote name."
    Assert-True ([bool]$oauthState.verifiedAt) "Successful OAuth recovery must record its fresh verification time."
    Assert-True ($oauthTrace -match 'args=config reconnect "Drive A:"') `
        "OAuth recovery must pass the discovered remote name with spaces to the fixture executable."
    Write-Output "PASS: fixture OAuth reconnect followed by a fresh successful check"

    $unverifiedOAuthFixture = Join-Path $TemporaryRoot "oauth-unverified-fixture"
    New-FixtureProject -Path $unverifiedOAuthFixture -RemoteNames @("Drive A") -Scenario "reconnect-unverified"
    $unverifiedRecoveryFailed = $false
    try {
        & (Join-Path $unverifiedOAuthFixture "oauth-reconnect.ps1") `
            -RemoteName "Drive A" -ProjectRoot $unverifiedOAuthFixture
    }
    catch {
        $unverifiedRecoveryFailed = $true
    }
    $unverifiedOAuthState = Get-Content -LiteralPath (Join-Path $unverifiedOAuthFixture "recovery-state.json") -Raw |
        ConvertFrom-Json -ErrorAction Stop
    Assert-True $unverifiedRecoveryFailed "An unverified reconnect must return a failure."
    Assert-True ($unverifiedOAuthState.state -eq "failed") `
        "OAuth recovery must not report success when the fresh access check fails."
    Write-Output "PASS: fixture OAuth reconnect remains failed when fresh access is unavailable"

    $healthFixture = Join-Path $TemporaryRoot "health-fixture"
    New-FixtureProject -Path $healthFixture
    $status = Invoke-FixtureHealthCheck -Path $healthFixture
    Assert-True ($status.remotes.Count -eq 2) "Expected the two fixture remotes to be discovered."
    Assert-True ($status.remotes[1].name -ceq "Drive A") "Remote names with spaces must be preserved exactly."
    Assert-True ($status.remotes[1].backendType -eq "mock") "Backend badges must come from Rclone metadata."
    Assert-True ($status.remotes[0].accessStatus -eq "available") "Expected the fixture remote access check to pass."
    Assert-True ($status.remotes[0].mountStatus -eq "unassigned") "Mount mappings must remain optional."
    Write-Output "PASS: first check, exact discovery, backend metadata, optional mounts"

    $unicodeFixture = Join-Path $TemporaryRoot "unicode-fixture"
    $unicodeRemoteName = "München Drive"
    New-FixtureProject -Path $unicodeFixture -RemoteNames @($unicodeRemoteName)
    $consoleEncoding = [System.Text.Encoding]::GetEncoding([Console]::OutputEncoding.CodePage)
    [System.IO.File]::WriteAllLines(
        (Join-Path $unicodeFixture "remotes.txt"),
        @($unicodeRemoteName),
        $consoleEncoding
    )
    $unicodeStatus = Invoke-FixtureHealthCheck -Path $unicodeFixture
    Assert-True ($unicodeStatus.remotes.Count -eq 1 -and $unicodeStatus.remotes[0].name -ceq $unicodeRemoteName) `
        "Unicode remote names must survive Rclone discovery and UTF-8 snapshot serialization."
    $legacyMountEvent = [ordered]@{
        severity = "Critical"
        category = "Mount Missing"
        timestamp = "2026-12-14T16:59:00Z"
        lastObserved = "2026-12-14T16:59:00Z"
        remote = $unicodeRemoteName
        rawMessage = "mount missing"
        summary = "$unicodeRemoteName mount missing"
    }
    $legacySnapshot = [ordered]@{
        remotes = $unicodeStatus.remotes
        logAnalysis = [ordered]@{ recentEvents = @($legacyMountEvent) }
    }
    [System.IO.File]::WriteAllText(
        (Join-Path $unicodeFixture "status.json"),
        ($legacySnapshot | ConvertTo-Json -Depth 10),
        [System.Text.UTF8Encoding]::new($false)
    )
    $unicodeStatus = Invoke-FixtureHealthCheck -Path $unicodeFixture
    $preservedLegacyEvent = @($unicodeStatus.logAnalysis.history |
        Where-Object { $_.remote -ceq $unicodeRemoteName } | Select-Object -First 1)
    Assert-True ($preservedLegacyEvent.Count -eq 1) `
        "Legacy recentEvents must be retained when history is absent."
    Assert-True ($preservedLegacyEvent[0].remote -ceq $unicodeRemoteName) `
        "Unicode remote names must round-trip unchanged through legacy snapshot reads."

    $legacySnapshot.logAnalysis = [ordered]@{ summary = "Legacy snapshot without event collections" }
    [System.IO.File]::WriteAllText(
        (Join-Path $unicodeFixture "status.json"),
        ($legacySnapshot | ConvertTo-Json -Depth 10),
        [System.Text.UTF8Encoding]::new($false)
    )
    $unicodeStatus = Invoke-FixtureHealthCheck -Path $unicodeFixture
    Assert-True ($unicodeStatus.logAnalysis.history.Count -eq 0) `
        "A legacy snapshot without history or recentEvents should produce an empty history without failing."

    [System.IO.File]::WriteAllText(
        (Join-Path $unicodeFixture "status.json"),
        ([ordered]@{ remotes = $unicodeStatus.remotes } | ConvertTo-Json -Depth 10),
        [System.Text.UTF8Encoding]::new($false)
    )
    [System.IO.File]::WriteAllText(
        (Join-Path $unicodeFixture "scenario.txt"),
        "discovery-fail",
        [System.Text.Encoding]::ASCII
    )
    $unicodeStatus = Invoke-FixtureHealthCheck -Path $unicodeFixture
    Assert-True ($unicodeStatus.inventoryStale -eq $true -and $unicodeStatus.remotes.Count -eq 1) `
        "A stale legacy snapshot without optional summary fields must preserve its inventory."
    Assert-True ($null -eq $unicodeStatus.logAnalysis) `
        "A stale legacy snapshot without logAnalysis should not fail or invent historical logs."
    Write-Output "PASS: legacy optional snapshot fields and Unicode remote names"

    [System.IO.File]::WriteAllLines(
        (Join-Path $healthFixture "remotes.txt"),
        @("Archive", "Drive A", "Archive Europe"),
        [System.Text.Encoding]::ASCII
    )
    $status = Invoke-FixtureHealthCheck -Path $healthFixture
    Assert-True ($status.remotes.Count -eq 3) "A newly configured remote should appear on the next health check."
    Assert-True ($status.remotes[2].name -ceq "Archive Europe") "New names with spaces must remain exact."
    Write-Output "PASS: automatic discovery of a newly added remote"

    [System.IO.File]::WriteAllText((Join-Path $healthFixture "scenario.txt"), "no-quota", [System.Text.Encoding]::ASCII)
    $status = Invoke-FixtureHealthCheck -Path $healthFixture
    Assert-True ($status.remotes[0].status -eq "Healthy") "Missing quota must not fail access health."
    Assert-True ($status.remotes[0].quotaStatus -eq "unavailable") "Missing quota must have its own state."
    Write-Output "PASS: missing quota is distinct from access failure"

    [System.IO.File]::WriteAllText((Join-Path $healthFixture "scenario.txt"), "normal", [System.Text.Encoding]::ASCII)
    $logDirectory = Join-Path $healthFixture "logs"
    New-Item -Path $logDirectory -ItemType Directory -Force | Out-Null
    [System.IO.File]::WriteAllLines(
        (Join-Path $logDirectory "Archive.log"),
        @(
            '2026/12/14 17:00:00 ERROR : invalid_grant token=secret-one contact=operator@example.com',
            '2026/12/14 17:01:00 ERROR : invalid_grant token=secret-two contact=operator@example.com'
        ),
        [System.Text.Encoding]::ASCII
    )
    $status = Invoke-FixtureHealthCheck -Path $healthFixture
    $groupedEvent = @($status.logAnalysis.history | Where-Object { $_.remote -ceq "Archive" }) |
        Select-Object -First 1
    Assert-True ($groupedEvent.count -eq 2) "Repeated log entries should be grouped with an occurrence count."
    Assert-True ($groupedEvent.lastObserved -like "*17:01:00*") "Grouped logs should show the most recent observation."
    Assert-True ($groupedEvent.resolved -eq $true) "A successful fresh check should mark the old error resolved."
    Assert-True ($groupedEvent.rawMessage -notmatch "secret-one|secret-two|operator@example.com") `
        "Sensitive log values must be redacted before status output."
    Write-Output "PASS: grouped, redacted, resolved log history"

    [System.IO.File]::WriteAllText((Join-Path $healthFixture "scenario.txt"), "access-fail", [System.Text.Encoding]::ASCII)
    if (Test-Path -LiteralPath $TraceFile) {
        Remove-Item -LiteralPath $TraceFile -Force
    }
    $status = Invoke-FixtureHealthCheck -Path $healthFixture
    Assert-True ($status.remotes[0].accessStatus -eq "unavailable") `
        "Access failure should be represented separately: $($status.remotes[0] | ConvertTo-Json -Compress); calls: $(Get-Content -LiteralPath $TraceFile -Raw)"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $healthFixture "recovery-state.json"))) `
        "A -NoUi health check must not start recovery by default."
    $calls = Get-Content -LiteralPath $TraceFile -Raw
    Assert-True ($calls -notmatch '(?i)\bmount\b|config reconnect') `
        "Monitoring-only health checks must not restart mounts or reconnect remotes."
    Assert-True ($status.remotes[0].consecutiveFailures -eq 1 -and $status.remotes[0].lastHealthyAt) `
        "A first failure must retain the last healthy observation and record a streak of one."
    $secondFailure = Invoke-FixtureHealthCheck -Path $healthFixture
    Assert-True ($secondFailure.remotes[0].consecutiveFailures -eq 2 -and
        $secondFailure.remotes[0].lastHealthyAt -eq $status.remotes[0].lastHealthyAt) `
        "Consecutive failed probes must increase the count without replacing the last healthy date."
    Write-Output "PASS: scheduled-style health checks remain monitoring-only"

    [System.IO.File]::WriteAllText((Join-Path $healthFixture "scenario.txt"), "normal", [System.Text.Encoding]::ASCII)
    $statusBeforeFailure = Invoke-FixtureHealthCheck -Path $healthFixture
    Assert-True ($statusBeforeFailure.remotes[0].consecutiveFailures -eq 0 -and $statusBeforeFailure.remotes[0].lastSuccessfulHealthCheckAt) "A successful probe must reset the streak and record its timestamp."
    [System.IO.File]::WriteAllText((Join-Path $healthFixture "scenario.txt"), "discovery-fail", [System.Text.Encoding]::ASCII)
    $status = Invoke-FixtureHealthCheck -Path $healthFixture
    Assert-True ($status.inventoryStale -eq $true) "Failed discovery must mark the inventory stale."
    Assert-True ($status.remotes.Count -eq 3) "Failed discovery must retain the last successful inventory."
    Assert-True ($status.checkedAt -eq $statusBeforeFailure.checkedAt) "Failed discovery must preserve the last successful check timestamp."
    Assert-True ($status.discoveryError -notmatch "mock-secret") "Discovery errors must be redacted."
    Write-Output "PASS: stale discovery preserves the last successful inventory"

    $missingExecutable = Get-Content -LiteralPath (Join-Path $healthFixture "settings.json") -Raw | ConvertFrom-Json
    $missingExecutable.rcloneExecutable = "not-installed.exe"
    [System.IO.File]::WriteAllText(
        (Join-Path $healthFixture "settings.json"),
        ($missingExecutable | ConvertTo-Json -Depth 4),
        [System.Text.Encoding]::UTF8
    )
    $status = Invoke-FixtureHealthCheck -Path $healthFixture
    Assert-True ($status.initialState -eq "missing-rclone") "Missing Rclone needs a dedicated first-run state."
    Assert-True ($status.remotes.Count -eq 3) "Missing Rclone should retain last known remotes as stale."
    Write-Output "PASS: missing executable state preserves last known inventory"

    $emptyFixture = Join-Path $TemporaryRoot "empty-fixture"
    New-FixtureProject -Path $emptyFixture -RemoteNames @()
    $status = Invoke-FixtureHealthCheck -Path $emptyFixture
    Assert-True ($status.initialState -eq "empty-inventory") "An empty Rclone configuration needs a distinct first-run state."
    Assert-True ($status.remotes.Count -eq 0) "Empty inventory should not invent remote rows."
    Write-Output "PASS: empty remote inventory state"

    $demoFixture = Join-Path $TemporaryRoot "demo-fixture"
    New-FixtureProject -Path $demoFixture -RemoteNames @("Box Work", "Archive Europe") -Scenario "mixed-demo"
    $demoLogDirectory = Join-Path $demoFixture "logs"
    New-Item -Path $demoLogDirectory -ItemType Directory -Force | Out-Null
    [System.IO.File]::WriteAllLines(
        (Join-Path $demoLogDirectory "Box_Work.log"),
        @('2026/12/14 17:42:10 ERROR : invalid_grant token=mock-secret contact=operator@example.com'),
        [System.Text.Encoding]::ASCII
    )
    $demoStatus = Invoke-FixtureHealthCheck -Path $demoFixture
    $boxRemote = @($demoStatus.remotes | Where-Object { $_.name -ceq "Box Work" }) | Select-Object -First 1
    $archiveRemote = @($demoStatus.remotes | Where-Object { $_.name -ceq "Archive Europe" }) | Select-Object -First 1
    Assert-True ($boxRemote.status -eq "Token Expired") "Synthetic authentication failures should classify as token expiry."
    Assert-True ($archiveRemote.status -eq "Healthy") "The mixed fixture should keep unrelated remotes healthy."
    Assert-True ($demoStatus.logAnalysis.latestCriticalEvent.remote -ceq "Box Work") `
        "Critical log analysis should correlate the event with the exact remote."
    Assert-True ($demoStatus.logAnalysis.latestCriticalEvent.rawMessage -notmatch "mock-secret|operator@example.com") `
        "Critical diagnostics should be redacted before display."
    Write-Output "PASS: mixed synthetic incident and critical log correlation"

    $apiFixture = Join-Path $TemporaryRoot "api-fixture"
    $apiHealthGate = Join-Path $apiFixture "allow-health-check.txt"
    $env:RCLONE_MOCK_GATE = $apiHealthGate
    New-FixtureProject -Path $apiFixture -Scenario "gated"
    [System.IO.File]::WriteAllText(
        (Join-Path $apiFixture "mount-clouds.ps1"),
        @'
param(
    [Guid]$RecoveryId = [Guid]::Empty,
    [string]$ProjectRoot = $PSScriptRoot,
    [string]$PreviousMountPlanPath
)
$ErrorActionPreference = "Stop"
$state = [ordered]@{
    actionId = $RecoveryId.ToString()
    action = "mount-restart"
    state = "recovered"
    message = "Fixture managed mounts restarted."
    startedAt = (Get-Date).ToString("o")
    updatedAt = (Get-Date).ToString("o")
    verifiedAt = (Get-Date).ToString("o")
}
[System.IO.File]::WriteAllText(
    (Join-Path $ProjectRoot "recovery-state.json"),
    ($state | ConvertTo-Json -Depth 5),
    [System.Text.UTF8Encoding]::new($false)
)
if ($PreviousMountPlanPath -and (Test-Path -LiteralPath $PreviousMountPlanPath -PathType Leaf)) {
    Remove-Item -LiteralPath $PreviousMountPlanPath -Force
}
'@,
        [System.Text.UTF8Encoding]::new($false)
    )
    $port = Get-Random -Minimum 19000 -Maximum 29000
    $apiScriptPath = Join-Path $apiFixture "start-api.ps1"
    $apiOutputPath = Join-Path $TemporaryRoot "api-server.stdout.log"
    $apiErrorPath = Join-Path $TemporaryRoot "api-server.stderr.log"
    $apiStartupDirectory = Join-Path $apiFixture "Startup"
    New-Item -Path $apiStartupDirectory -ItemType Directory -Force | Out-Null
    $apiArguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "{0}" -Port {1} -StartupDirectory "{2}"' -f `
        $apiScriptPath, $port, $apiStartupDirectory
    $apiProcess = Start-Process -FilePath (Get-Command powershell.exe -ErrorAction Stop).Source `
        -ArgumentList $apiArguments `
        -WorkingDirectory $apiFixture `
        -WindowStyle Hidden `
        -RedirectStandardOutput $apiOutputPath `
        -RedirectStandardError $apiErrorPath `
        -PassThru
    $baseUri = "http://localhost:$port"
    try {
        $ready = $false
        $lastStartError = ""
        $rootStatus = $null
        for ($attempt = 0; $attempt -lt 30 -and -not $ready; $attempt++) {
            Start-Sleep -Milliseconds 250
            try {
                $rootResponse = Invoke-WebRequest -Uri "$baseUri/" -TimeoutSec 2 -UseBasicParsing
                $rootStatus = [int]$rootResponse.StatusCode
                $ready = $true
            }
            catch {
                $lastStartError = $_.Exception.Message
                $responseProperty = $_.Exception.PSObject.Properties["Response"]
                $errorResponse = if ($responseProperty) { $responseProperty.Value } else { $null }
                if ($errorResponse) {
                    $rootStatus = [int]$errorResponse.StatusCode
                    try {
                        $responseBody = ""
                        if ($errorResponse.PSObject.Methods["GetResponseStream"]) {
                            $reader = [System.IO.StreamReader]::new($errorResponse.GetResponseStream())
                            $responseBody = $reader.ReadToEnd()
                            $reader.Dispose()
                        }
                        elseif ($errorResponse.PSObject.Properties["Content"] -and $errorResponse.Content) {
                            $responseBody = $errorResponse.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                        }
                        if ($responseBody) {
                            $lastStartError = "$lastStartError Response: $responseBody"
                        }
                    }
                    catch {
                        # Keep the original HTTP failure if the response body is unavailable.
                    }
                    $ready = $true
                }
                if ($apiProcess.HasExited) {
                    $processOutput = @(
                        Get-Content -LiteralPath $apiOutputPath -Raw -ErrorAction SilentlyContinue
                        Get-Content -LiteralPath $apiErrorPath -Raw -ErrorAction SilentlyContinue
                    ) -join "`n"
                    throw "Local API fixture process exited before it became ready. $processOutput"
                }
            }
        }
        Assert-True $ready "Local API fixture failed to start: $lastStartError"
        Assert-True ($rootStatus -eq 200) "Dashboard route returned HTTP $rootStatus. $lastStartError"
        Assert-True ($rootResponse.Content -match 'id="save-mounts-button"' -and
            $rootResponse.Content -match '/mount-preferences/apply' -and
            $rootResponse.Content -match 'mount-letter-select') `
            "The dashboard must render all-remotes drive controls and the save-and-restart action."

        $firstSnapshot = Invoke-RestMethod -Uri "$baseUri/status" -TimeoutSec 10
        Assert-True ($firstSnapshot.remotes.Count -eq 2) "Clean API startup should discover fixture remotes."
        Assert-True ($firstSnapshot.initialState -eq "first-check-in-progress") `
            "The clean start should report the first health check in progress."
        Assert-True (-not $firstSnapshot.snapshotStale) "A fresh API snapshot must not be marked stale."
        [System.IO.File]::WriteAllText($apiHealthGate, "continue", [System.Text.UTF8Encoding]::new($false))
        $favicon = Invoke-WebRequest -Uri "$baseUri/favicon.svg" -TimeoutSec 5 -UseBasicParsing
        Assert-True ($favicon.StatusCode -eq 200) "Local API should serve the SVG favicon."
        Assert-True ($favicon.Headers["Content-Type"] -like "image/svg+xml*") "Favicon content type must be SVG."
        Write-Output "PASS: clean local API start and favicon content type"

        $mountPreferences = Invoke-RestMethod -Uri "$baseUri/mount-preferences" -TimeoutSec 10
        $archivePreference = @($mountPreferences.preferences | Where-Object remote -ceq "Archive")
        Assert-True ($archivePreference.Count -eq 1 -and $archivePreference[0].availableDrives.Count -gt 0) `
            "The API did not return a safe drive-letter inventory for Archive."
        $fixtureDrive = [string]$archivePreference[0].availableDrives[0]
        $savedPreference = Invoke-RestMethod -Uri "$baseUri/mount-preferences" -Method POST `
            -ContentType "application/json" -Body (@{
                remoteName = "Archive"
                drive = $fixtureDrive
                autoMount = $true
            } | ConvertTo-Json -Compress) -TimeoutSec 10
        Assert-True ($savedPreference.ok -and $savedPreference.startup.enabled -and
            $savedPreference.startup.mountsDrives) "Saving AutoMount did not update the owned Startup Apps entry."
        $savedMounts = Get-Content -LiteralPath (Join-Path $apiFixture "mounts.json") -Raw -Encoding UTF8 |
            ConvertFrom-Json
        Assert-True ($savedMounts.mounts.Count -eq 1 -and $savedMounts.mounts[0].remote -ceq "Archive" -and
            $savedMounts.mounts[0].drive -ceq $fixtureDrive -and $savedMounts.mounts[0].autoMount) `
            "The API did not persist the exact remote, drive letter and AutoMount choice."
        $removedPreference = Invoke-RestMethod -Uri "$baseUri/mount-preferences" -Method POST `
            -ContentType "application/json" -Body (@{
                remoteName = "Archive"
                drive = $null
                autoMount = $false
            } | ConvertTo-Json -Compress) -TimeoutSec 10
        Assert-True ($removedPreference.ok -and $removedPreference.startup.enabled -and
            -not $removedPreference.startup.mountsDrives) `
            "Monitoring-only mode did not keep desktop startup while disabling sign-in AutoMount."
        Write-Output "PASS: API drive preference editing and owned Startup Apps synchronization"

        $batchPreferences = Invoke-RestMethod -Uri "$baseUri/mount-preferences" -TimeoutSec 10
        $batchDrives = @($batchPreferences.preferences[0].availableDrives)
        Assert-True ($batchDrives.Count -ge 2) "The fixture needs two drive letters for the batch API test."
        $batchResponse = Invoke-RestMethod -Uri "$baseUri/mount-preferences/apply" -Method POST `
            -ContentType "application/json" -Body (@{
                mappings = @(
                    @{remoteName="Archive";drive=$batchDrives[0];autoMount=$true},
                    @{remoteName="Drive A";drive=$batchDrives[1];autoMount=$false}
                )
            } | ConvertTo-Json -Depth 5 -Compress) -TimeoutSec 10
        Assert-True ($batchResponse.ok -and $batchResponse.actionId) `
            "Saving the complete remote inventory did not start managed-mount recovery."
        $batchMounts = Get-Content -LiteralPath (Join-Path $apiFixture "mounts.json") -Raw -Encoding UTF8 |
            ConvertFrom-Json
        Assert-True ($batchMounts.mounts.Count -eq 2 -and
            @($batchMounts.mounts | Where-Object remote -ceq "Archive").Count -eq 1 -and
            @($batchMounts.mounts | Where-Object remote -ceq "Drive A").Count -eq 1) `
            "The batch API did not write one mapping for every discovered fixture remote."
        $batchRecovery = $null
        for ($attempt = 0; $attempt -lt 40; $attempt++) {
            Start-Sleep -Milliseconds 100
            try {
                $batchRecovery = Get-Content -LiteralPath (Join-Path $apiFixture "recovery-state.json") `
                    -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
                if ($batchRecovery.actionId -eq $batchResponse.actionId -and $batchRecovery.state -eq "recovered") { break }
            } catch { $batchRecovery = $null }
        }
        Assert-True ($batchRecovery -and $batchRecovery.actionId -eq $batchResponse.actionId -and
            $batchRecovery.state -eq "recovered") "The batch API recovery worker did not complete."

        $duplicateBatchStatus = Get-HttpStatus -Uri "$baseUri/mount-preferences/apply" -Method POST `
            -ContentType "application/json" -Body (@{
                mappings = @(
                    @{remoteName="Archive";drive=$batchDrives[0];autoMount=$false},
                    @{remoteName="Drive A";drive=$batchDrives[0];autoMount=$false}
                )
            } | ConvertTo-Json -Depth 5 -Compress)
        Assert-True ($duplicateBatchStatus -eq 400) "Duplicate batch drive assignments must return HTTP 400."

        $stopResponse = Invoke-RestMethod -Uri "$baseUri/mount-preferences/apply" -Method POST `
            -ContentType "application/json" -Body (@{
                mappings = @(
                    @{remoteName="Archive";drive=$null;autoMount=$false},
                    @{remoteName="Drive A";drive=$null;autoMount=$false}
                )
            } | ConvertTo-Json -Depth 5 -Compress) -TimeoutSec 10
        Assert-True ($stopResponse.ok -and $stopResponse.actionId) `
            "Removing the last mapping did not start stop-only managed-mount recovery."
        $clearedMounts = Get-Content -LiteralPath (Join-Path $apiFixture "mounts.json") -Raw -Encoding UTF8 |
            ConvertFrom-Json
        Assert-True ($clearedMounts.mounts.Count -eq 0) "Monitoring-only batch mode did not clear current mappings."
        for ($attempt = 0; $attempt -lt 40; $attempt++) {
            Start-Sleep -Milliseconds 100
            $remainingPlans = @(Get-ChildItem -LiteralPath $apiFixture -Filter "recovery-mount-plan-*.json" -File)
            if ($remainingPlans.Count -eq 0) { break }
        }
        Assert-True (@(Get-ChildItem -LiteralPath $apiFixture -Filter "recovery-mount-plan-*.json" -File).Count -eq 0) `
            "The stop-only recovery plan was not consumed and removed by the worker."
        $recoveryPath = Join-Path $apiFixture "recovery-state.json"
        [System.IO.File]::WriteAllText(
            $recoveryPath,
            (@{
                actionId = [Guid]::NewGuid().ToString()
                action = "mount-restart"
                state = "started"
                message = "Fixture recovery remains active."
                startedAt = (Get-Date).ToString("o")
                updatedAt = (Get-Date).ToString("o")
                verifiedAt = $null
            } | ConvertTo-Json -Depth 5),
            [System.Text.UTF8Encoding]::new($false)
        )
        $mountsBeforeConflict = Get-Content -LiteralPath (Join-Path $apiFixture "mounts.json") -Raw -Encoding UTF8
        $conflictingRecoveryStatus = Get-HttpStatus -Uri "$baseUri/mount-preferences/apply" -Method POST `
            -ContentType "application/json" -Body (@{
                mappings = @(
                    @{remoteName="Archive";drive=$batchDrives[0];autoMount=$true},
                    @{remoteName="Drive A";drive=$null;autoMount=$false}
                )
            } | ConvertTo-Json -Depth 5 -Compress)
        Assert-True ($conflictingRecoveryStatus -eq 409) `
            "A batch save must not start while another recovery is active."
        Assert-True ((Get-Content -LiteralPath (Join-Path $apiFixture "mounts.json") -Raw -Encoding UTF8) -ceq
            $mountsBeforeConflict) "A failed recovery launch did not roll back mounts.json exactly."
        $rolledBackPreferences = Invoke-RestMethod -Uri "$baseUri/mount-preferences" -TimeoutSec 10
        Assert-True (-not $rolledBackPreferences.startup.mountsDrives) `
            "A failed recovery launch did not restore the owned Startup Apps mount state."
        Remove-Item -LiteralPath $recoveryPath -Force
        Write-Output "PASS: atomic all-remotes mapping save, duplicate rejection, restart and stop-only recovery"

        $scheduledSnapshot = $firstSnapshot
        for ($attempt = 0; $attempt -lt 120 -and -not $scheduledSnapshot.checkedAt; $attempt++) {
            Start-Sleep -Milliseconds 250
            try {
                $scheduledSnapshot = Get-Content -LiteralPath (Join-Path $apiFixture "status.json") `
                    -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
            }
            catch {
                $scheduledSnapshot = $firstSnapshot
            }
        }
        if (-not $scheduledSnapshot.checkedAt) {
            $backgroundStatus = $scheduledSnapshot | ConvertTo-Json -Depth 10 -Compress
            $backgroundOutput = @(
                Get-Content -LiteralPath $apiOutputPath -Raw -ErrorAction SilentlyContinue
                Get-Content -LiteralPath $apiErrorPath -Raw -ErrorAction SilentlyContinue
                Get-Content -LiteralPath $TraceFile -Tail 30 -ErrorAction SilentlyContinue
            ) -join "`n"
            throw "The API did not complete its background health check. Status: $backgroundStatus Output: $backgroundOutput"
        }
        $scheduledSnapshot = Invoke-RestMethod -Uri "$baseUri/status" -TimeoutSec 10
        Assert-True ([bool]$scheduledSnapshot.checkedAt) `
            "The API did not expose the completed background health check."
        Write-Output "PASS: API background health check completed using the fixture executable"

        $apiStatusPath = Join-Path $apiFixture "status.json"
        $apiBaselineStatus = Get-Content -LiteralPath $apiStatusPath -Raw -Encoding UTF8
        $unicodeLogEvent = [ordered]@{
            severity = "Information"
            category = "Routine maintenance"
            timestamp = "2026-12-14T17:49:00Z"
            remote = "München Drive"
            rawMessage = "Routine maintenance completed"
            summary = "Routine maintenance completed"
        }
        $unicodeApiSnapshot = [ordered]@{
            schemaVersion = 2
            checkedAt = $scheduledSnapshot.checkedAt
            remotes = @($scheduledSnapshot.remotes)
            logAnalysis = [ordered]@{ history = @($unicodeLogEvent) }
            activity = @()
        }
        [System.IO.File]::WriteAllText(
            $apiStatusPath,
            ($unicodeApiSnapshot | ConvertTo-Json -Depth 10),
            [System.Text.UTF8Encoding]::new($false)
        )
        $unicodeApiStatus = Invoke-RestMethod -Uri "$baseUri/status" -TimeoutSec 10
        Assert-True ($unicodeApiStatus.logAnalysis.history[0].remote -ceq "München Drive") `
            "The local API must read and serve Unicode status values unchanged."
        [System.IO.File]::WriteAllText($apiStatusPath, $apiBaselineStatus, [System.Text.UTF8Encoding]::new($false))
        Write-Output "PASS: local API preserves UTF-8 snapshot content"

        [System.IO.File]::WriteAllLines(
            (Join-Path $apiFixture "remotes.txt"),
            @("Archive", "Drive A", "Archive Europe"),
            [System.Text.Encoding]::ASCII
        )
        $refreshed = Invoke-RestMethod -Uri "$baseUri/status" -TimeoutSec 10
        Assert-True ($refreshed.remotes.Count -eq 3) "Status refresh should discover newly configured remotes."
        Assert-True ($refreshed.remotes[2].name -ceq "Archive Europe") "API refresh must preserve names with spaces."
        Write-Output "PASS: API refresh discovers new remotes without a network check"

        [System.IO.File]::WriteAllText((Join-Path $apiFixture "scenario.txt"), "discovery-fail", [System.Text.Encoding]::ASCII)
        $stale = Invoke-RestMethod -Uri "$baseUri/status" -TimeoutSec 10
        Assert-True ($stale.inventoryStale -eq $true) "API should mark failed discovery stale."
        Assert-True ($stale.remotes.Count -eq 3) "API should preserve the last successful inventory."
        Assert-True ($stale.discoveryError -notmatch "mock-secret") "API diagnostics should redact mock credentials."
        Write-Output "PASS: API serves a redacted stale inventory after discovery failure"

        [System.IO.File]::WriteAllText((Join-Path $apiFixture "scenario.txt"), "normal", [System.Text.Encoding]::ASCII)
        $invalidTargetStatus = Get-HttpStatus -Uri "$baseUri/reconnect" -Method POST `
            -ContentType "application/json" -Body '{"remoteName":"Not Configured"}'
        Assert-True ($invalidTargetStatus -eq 400) `
            "API must reject OAuth targets absent from the current inventory (HTTP $invalidTargetStatus)."
        $restartStatus = Get-HttpStatus -Uri "$baseUri/restart" -Method POST
        Assert-True ($restartStatus -eq 409) "API must refuse a mount restart without managed drive mappings."
        $healthBodyStatus = Get-HttpStatus -Uri "$baseUri/health" -Method POST `
            -ContentType "text/plain" -Body "unexpected"
        Assert-True ($healthBodyStatus -eq 400) "Health actions must reject unexpected request bodies."
        Write-Output "PASS: action request validation blocks unintended recovery"
    }
    finally {
        if ($apiProcess) {
            if (-not $apiProcess.HasExited) {
                Stop-Process -Id $apiProcess.Id -ErrorAction SilentlyContinue
                $apiProcess.WaitForExit(5000) | Out-Null
            }
            $apiProcess.Dispose()
        }
    }

    $unicodeFixture = Join-Path $TemporaryRoot "unicode-json"
    New-Item -Path $unicodeFixture -ItemType Directory -Force | Out-Null
    $unicodeRemoteName = "M$([char]0x00FC)nchen Drive - Caf$([char]0x00E9)"
    $unicodeStatusPath = Join-Path $unicodeFixture "status.json"
    Write-AtomicJsonFile -Path $unicodeStatusPath -Value ([ordered]@{
        remotes = @(
            [ordered]@{
                name = $unicodeRemoteName
                status = "Healthy"
                accessStatus = "available"
                mounted = $true
                mountStatus = "available"
            }
        )
    })
    $roundTrippedStatus = Get-Content -LiteralPath $unicodeStatusPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    Assert-True (Test-RemoteRecoveryOutcome -Status $roundTrippedStatus -RemoteName $unicodeRemoteName -ExpectedOutcome "Access") `
        "Unicode remote name did not round-trip through BOM-less UTF-8 status.json for access verification."
    Assert-True (Test-RemoteRecoveryOutcome -Status $roundTrippedStatus -RemoteName $unicodeRemoteName -ExpectedOutcome "Mount") `
        "Unicode remote name did not round-trip through BOM-less UTF-8 status.json for mount verification."
    $missingUtf8Reads = @(
        Get-ChildItem -Path $ProjectRoot -Filter *.ps1 -File |
            Where-Object { -not $_.Name.StartsWith(".", [StringComparison]::Ordinal) } |
            ForEach-Object {
                Select-String -LiteralPath $_.FullName -Pattern 'Get-Content.*ConvertFrom-Json'
            } |
            Where-Object { $_.Line -notmatch '-Encoding\s+UTF8\b' }
    )
    Assert-True ($missingUtf8Reads.Count -eq 0) `
        ("Found JSON reads missing -Encoding UTF8: " + (($missingUtf8Reads | ForEach-Object { "$($_.Filename):$($_.LineNumber)" }) -join ", "))
    Write-Output "PASS: BOM-less UTF-8 JSON reads preserve Unicode remote names"

    Write-Output "All synthetic Mission Control checks passed."
}
finally {
    if ($PreviousTrace) {
        $env:RCLONE_MOCK_TRACE = $PreviousTrace
    }
    else {
        Remove-Item Env:RCLONE_MOCK_TRACE -ErrorAction SilentlyContinue
    }
    if ($PreviousGate) {
        $env:RCLONE_MOCK_GATE = $PreviousGate
    }
    else {
        Remove-Item Env:RCLONE_MOCK_GATE -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $TemporaryRoot) {
        Remove-FixtureDirectory -Path $TemporaryRoot
    }
}
