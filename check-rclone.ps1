param(
    [switch]$NoUi,

    [string]$ProjectRoot = $PSScriptRoot,

    [Guid]$RecoveryId = [Guid]::Empty
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
$CommonScript = Join-Path $ScriptRoot "rclone-common.ps1"
if (-not (Test-Path -LiteralPath $CommonScript -PathType Leaf)) {
    throw "Rclone helper module not found: $CommonScript"
}
. $CommonScript

$Settings = Get-ControlCenterSettings -ProjectRoot $ScriptRoot
$LogDirectory = Resolve-ControlCenterPath -Path $Settings.logDirectory -ProjectRoot $ScriptRoot
$StatusFile = Join-Path $ScriptRoot "status.json"
$RecoveryStateFile = Join-Path $ScriptRoot "recovery-state.json"
$PreviousStatus = $null
if (Test-Path -LiteralPath $StatusFile -PathType Leaf) {
    try {
        $PreviousStatus = Get-Content -LiteralPath $StatusFile -Raw -Encoding UTF8 |
            ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        Write-Warning "Could not read the previous dashboard snapshot; a new snapshot will be written."
    }
}

$PreviousStatusLogAnalysis = Get-ObjectPropertyValue -InputObject $PreviousStatus -Name "logAnalysis"
$PreviousLogHistory = Get-ObjectPropertyValue -InputObject $PreviousStatusLogAnalysis -Name "history"
$PreviousRecentEvents = Get-ObjectPropertyValue -InputObject $PreviousStatusLogAnalysis -Name "recentEvents"
$PreviousLogEvents = if ($null -ne $PreviousLogHistory) {
    @($PreviousLogHistory)
}
elseif ($null -ne $PreviousRecentEvents) {
    @($PreviousRecentEvents)
}
else {
    @()
}
$PreviousRemotes = @(Get-ObjectPropertyValue -InputObject $PreviousStatus -Name "remotes" -DefaultValue @())
$PreviousActivity = @(Get-ObjectPropertyValue -InputObject $PreviousStatus -Name "activity" -DefaultValue @())

$activeRecovery = if (Test-Path -LiteralPath $RecoveryStateFile -PathType Leaf) {
    try {
        Get-Content -LiteralPath $RecoveryStateFile -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        $null
    }
}
if ($activeRecovery -and $activeRecovery.state -in @("started", "awaiting-sign-in", "verifying") -and
    $activeRecovery.actionId -ne $RecoveryId.ToString() -and $activeRecovery.updatedAt) {
    try {
        $recoveryAge = (Get-Date) - (ConvertTo-ControlCenterDateTime -Value $activeRecovery.updatedAt)
        if ($recoveryAge.TotalMinutes -lt 60) {
            Write-Warning "Health check deferred while an operator recovery action is active."
            return
        }
    }
    catch {
        Write-Warning "Health check deferred because recovery state is invalid."
        return
    }
}

$RcloneExe = Resolve-RcloneExecutable -ProjectRoot $ScriptRoot -Settings $Settings
$RemoteDiscoveryError = $null
$RemoteDefinitions = @()
if ($RcloneExe) {
    try {
        $RemoteDefinitions = @(Get-ConfiguredRemotes -RcloneExecutable $RcloneExe)
    }
    catch {
        $RemoteDiscoveryError = Protect-DiagnosticText -Text $_.Exception.Message
    }
}
else {
    $RemoteDiscoveryError = "Rclone executable was not found. Add Rclone to PATH or configure rcloneExecutable."
}

if ($RemoteDiscoveryError) {
    $previousRemotes = $PreviousRemotes
    $previousActivity = $PreviousActivity
    $initialState = if (-not $RcloneExe) {
        "missing-rclone"
    }
    elseif ($PreviousStatus) {
        "inventory-stale"
    }
    else {
        "first-check-in-progress"
    }
    $staleSnapshot = [ordered]@{
        schemaVersion = 2
        initialState = $initialState
        inventoryStale = $true
        snapshotStale = $true
        discoveryError = $RemoteDiscoveryError
        discoveryAttemptAt = (Get-Date).ToString("o")
        lastSuccessfulInventoryAt = Get-ObjectPropertyValue -InputObject $PreviousStatus `
            -Name "lastSuccessfulInventoryAt"
        checkedAt = Get-ObjectPropertyValue -InputObject $PreviousStatus -Name "checkedAt"
        lastCheck = Get-ObjectPropertyValue -InputObject $PreviousStatus -Name "lastCheck"
        total = $previousRemotes.Count
        healthy = Get-ObjectPropertyValue -InputObject $PreviousStatus -Name "healthy" -DefaultValue 0
        issues = Get-ObjectPropertyValue -InputObject $PreviousStatus -Name "issues" -DefaultValue 0
        healthPercentage = Get-ObjectPropertyValue -InputObject $PreviousStatus -Name "healthPercentage"
        healthScore = Get-ObjectPropertyValue -InputObject $PreviousStatus -Name "healthScore" `
            -DefaultValue "Unavailable"
        insight = if ($PreviousStatus) {
            "Remote discovery failed. The last successful inventory is shown as stale."
        }
        else {
            $RemoteDiscoveryError
        }
        remotes = $previousRemotes
        logAnalysis = $PreviousStatusLogAnalysis
        activity = $previousActivity
        recovery = if (Test-Path -LiteralPath $RecoveryStateFile -PathType Leaf) {
            Get-Content -LiteralPath $RecoveryStateFile -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction SilentlyContinue
        }
        else {
            $null
        }
    }
    Write-AtomicJsonFile -Path $StatusFile -Value $staleSnapshot -Depth 20
    Write-Warning $RemoteDiscoveryError
    return
}

$MountsByRemote = Get-ConfiguredMounts -ProjectRoot $ScriptRoot -Remotes $RemoteDefinitions

$AuthPopupLock = Join-Path $LogDirectory "auth-popup.lock"
$RecoveryLock = Join-Path $LogDirectory "recovery.lock"
$OAuthRepairScript = Join-Path $ScriptRoot "oauth-repair.vbs"
$NotificationStateFile = Join-Path $ScriptRoot "notification-state.json"
$SuccessIcon = Join-Path (Split-Path -Parent $ScriptRoot) "success.png"
$WarningIcon = Join-Path (Split-Path -Parent $ScriptRoot) "warning.png"
$ErrorIcon = Join-Path (Split-Path -Parent $ScriptRoot) "error.png"

$RecoveryScript = Join-Path $ScriptRoot "run-clouds-hidden.vbs"

$ExpiredClouds = [System.Collections.Generic.List[string]]::new()
$ProblemResults = [System.Collections.Generic.List[string]]::new()
$DashboardRemotes = [System.Collections.Generic.List[object]]::new()
$Activity = [System.Collections.Generic.List[object]]::new()
$Healthy = 0
$NeedRecovery = $false
$HasAuthProblem = $false
$Total = $RemoteDefinitions.Count

if ($PreviousStatus) {
    foreach ($event in $PreviousActivity) {
        if ($event) {
            $Activity.Add($event)
        }
    }
}

function Add-ActivityEvent {
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [string]$Remote,

        [string]$Severity,

        [DateTime]$Timestamp = (Get-Date)
    )

    $activityEvent = [ordered]@{
        timestamp = $Timestamp.ToString("o")
        message = $Message
        remote = $Remote
    }
    if ($Severity) {
        $activityEvent.severity = $Severity
    }
    $Activity.Insert(0, $activityEvent)

    while ($Activity.Count -gt 30) {
        $Activity.RemoveAt($Activity.Count - 1)
    }
}

function Test-StaleLock {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [int]$MaximumAgeMinutes
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $false
    }

    $lockAge = (Get-Date) - (Get-Item -LiteralPath $Path).LastWriteTime
    if ($lockAge.TotalMinutes -ge $MaximumAgeMinutes) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        return $false
    }

    return $true
}

function Test-MountedDrive {
    param(
        [Parameter(Mandatory)]
        [string]$Drive
    )

    try {
        return [bool](Get-Item -LiteralPath "${Drive}:\" -ErrorAction Stop)
    }
    catch {
        return $false
    }
}

function Get-ProblemSummary {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [string]$Category
    )

    switch ($Category) {
        "rclone_missing" { return "Rclone could not be found, so $Name cannot be checked or mounted." }
        "oauth_expired" { return "$Name needs OAuth reauthentication because its token has expired." }
        "authentication_failed" { return "$Name could not authenticate with the cloud service." }
        "authentication_problem" { return "$Name has an authentication problem that may require OAuth recovery." }
        "permission_denied" { return "The account connected to $Name does not have permission to access this remote." }
        "network_timeout" { return "$Name did not respond before the network request timed out." }
        "mount_missing" { return "$Name is currently offline because the mount drive is unavailable." }
        default { return "$Name is unreachable. Check the cloud service and network connection." }
    }
}

function Get-TroubleshootingSteps {
    param(
        [Parameter(Mandatory)]
        [string]$Category
    )

    switch ($Category) {
        "oauth_expired" {
            return @("Open OAuth Recovery Centre", "Reauthenticate the account", "Run Health Check")
        }
        "authentication_failed" {
            return @("Open OAuth Recovery Centre", "Verify the account credentials", "Run Health Check")
        }
        "authentication_problem" {
            return @("Open OAuth Recovery Centre", "Reauthenticate the account", "Run Health Check")
        }
        "permission_denied" {
            return @("Verify account permissions", "Reauthenticate if access has changed", "Run Health Check")
        }
        "network_timeout" {
            return @("Check the internet connection", "Restart Mounts", "Run Health Check")
        }
        "mount_missing" {
            return @("Restart Mounts", "Run Health Check", "Verify the configured drive letter")
        }
        "rclone_missing" {
            return @("Add Rclone to PATH or set rcloneExecutable in settings.json", "Restart Mounts", "Run Health Check")
        }
        default {
            return @("Check the internet connection and cloud service", "Restart Mounts", "Run Health Check")
        }
    }
}

function Get-ProblemDiagnostics {
    param(
        [Parameter(Mandatory)]
        [string]$Category
    )

    switch ($Category) {
        "oauth_expired" {
            return [ordered]@{
                type = "Token Expired"
                impact = "This remote cannot access cloud storage until its OAuth token is renewed."
                suggestedFix = "Open OAuth Recovery Centre and reauthenticate the account."
                severity = "Critical"
            }
        }
        "authentication_failed" {
            return [ordered]@{
                type = "Authentication Failed"
                impact = "This remote cannot access cloud storage with the current credentials."
                suggestedFix = "Open OAuth Recovery Centre and verify the account credentials."
                severity = "Critical"
            }
        }
        "authentication_problem" {
            return [ordered]@{
                type = "Authentication Failed"
                impact = "This remote may not be able to access cloud storage."
                suggestedFix = "Open OAuth Recovery Centre and reauthenticate the account."
                severity = "Critical"
            }
        }
        "mount_missing" {
            return [ordered]@{
                type = "Mount Missing"
                impact = "Applications cannot access this cloud through its configured drive letter."
                suggestedFix = "Restart Mounts, then verify the configured drive letter."
                severity = "Critical"
            }
        }
        "network_timeout" {
            return [ordered]@{
                type = "Network Timeout"
                impact = "Cloud requests may be delayed or temporarily unavailable."
                suggestedFix = "Check the internet connection, restart mounts, and run a health check."
                severity = "Warning"
            }
        }
        "permission_denied" {
            return [ordered]@{
                type = "Permission Denied"
                impact = "The connected account cannot access some or all remote content."
                suggestedFix = "Verify account permissions, then reauthenticate if access changed."
                severity = "Critical"
            }
        }
        "remote_unreachable" {
            return [ordered]@{
                type = "Remote Unreachable"
                impact = "The cloud service could not be reached, so remote content may be unavailable."
                suggestedFix = "Check the network and provider status, then run a health check."
                severity = "Critical"
            }
        }
        "rclone_missing" {
            return [ordered]@{
                type = "Unknown Failure"
                impact = "Rclone is unavailable, so this remote cannot be checked or mounted."
                suggestedFix = "Restore rclone.exe, restart mounts, and run a health check."
                severity = "Critical"
            }
        }
        default {
            return [ordered]@{
                type = "Unknown Failure"
                impact = "This remote is unavailable for an undetermined reason."
                suggestedFix = "Review the latest Rclone log and run a health check."
                severity = "Warning"
            }
        }
    }
}

function Get-StorageUsage {
    param(
        [Parameter(Mandatory)]
        [string]$Remote
    )

    try {
        $aboutOutput = & $RcloneExe about $Remote `
            --json `
            --timeout 10s `
            --contimeout 10s `
            --retries 1 2>&1
        $aboutExitCode = $LASTEXITCODE

        if ($aboutExitCode -ne 0) {
            Write-Warning "Quota information could not be queried for $Remote (rclone about exited with code $aboutExitCode)."
            return $null
        }

        $aboutJson = ($aboutOutput | ForEach-Object { $_.ToString() }) -join "`n"
        $usage = $aboutJson | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $usage.total -or $null -eq $usage.free -or $null -eq $usage.used) {
            return $null
        }

        $totalBytes = [int64]$usage.total
        $freeBytes = [int64]$usage.free
        $usedBytes = [int64]$usage.used
        $reportedTotal = [double]$totalBytes
        $reconciliation = if ($reportedTotal -gt 0) {
            [Math]::Abs((([double]$freeBytes + [double]$usedBytes) - $reportedTotal) / $reportedTotal)
        }
        else {
            [double]::PositiveInfinity
        }

        return [ordered]@{
            total = $totalBytes
            free = $freeBytes
            used = $usedBytes
            usagePercent = if ($reportedTotal -gt 0) {
                [Math]::Round(([double]$usedBytes / $reportedTotal) * 100, 1)
            }
            else {
                $null
            }
            consistent = (
                $reportedTotal -gt 0 -and
                $freeBytes -ge 0 -and
                $usedBytes -ge 0 -and
                $freeBytes -le $totalBytes -and
                $usedBytes -le $totalBytes -and
                $reconciliation -le 0.1
            )
        }
    }
    catch {
        Write-Warning "Quota information for $Remote is unavailable: $($_.Exception.Message)"
        return $null
    }
}

if (-not (Test-Path -LiteralPath $LogDirectory -PathType Container)) {
    New-Item -Path $LogDirectory -ItemType Directory -Force | Out-Null
}

foreach ($RemoteInfo in $RemoteDefinitions) {
    $MountConfiguration = if ($MountsByRemote.ContainsKey($RemoteInfo.Name)) {
        $MountsByRemote[$RemoteInfo.Name]
    }
    else {
        $null
    }
    $DriveOK = if ($MountConfiguration) {
        Test-MountedDrive -Drive $MountConfiguration.Drive.TrimEnd(":")
    }
    else {
        $null
    }
    $RemoteOK = $false
    $Output = ""
    $Latency = 0
    $Storage = $null

    try {
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $OutputLines = & $RcloneExe lsd $RemoteInfo.Remote `
            --timeout 10s `
            --contimeout 10s `
            --retries 1 `
            --retries-sleep 1s `
            --max-depth 1 2>&1
        $ExitCode = $LASTEXITCODE
        $stopwatch.Stop()
        $Latency = [Math]::Max(1, [int]$stopwatch.ElapsedMilliseconds)
        $Output = ($OutputLines | ForEach-Object { $_.ToString() }) -join "`n"

        if ($ExitCode -eq 0) {
            $RemoteOK = $true
        }
    }
    catch {
        $Output = $_.Exception.Message
    }

    if ($RemoteOK) {
        $Storage = Get-StorageUsage -Remote $RemoteInfo.Remote
    }

    $lastCheck = (Get-Date).ToString("HH:mm:ss")
    $checkedAt = (Get-Date).ToString("o")
    $mountStatus = if (-not $MountConfiguration) {
        "unassigned"
    }
    elseif ($DriveOK) {
        "available"
    }
    else {
        "unavailable"
    }
    $quotaStatus = if (-not $Storage) {
        "unavailable"
    }
    elseif ($Storage.consistent -eq $false) {
        "inconsistent"
    }
    else {
        "available"
    }

    if ($RemoteOK -and (-not $MountConfiguration -or $DriveOK)) {
        $Healthy++
        $DashboardRemotes.Add([ordered]@{
            name = $RemoteInfo.Name
            backendType = $RemoteInfo.Backend
            status = "Healthy"
            accessStatus = "available"
            mountStatus = $mountStatus
            quotaStatus = $quotaStatus
            problemCategory = $null
            problemType = $null
            problemSummary = $null
            impact = $null
            suggestedFix = $null
            severity = "Healthy"
            issue = $null
            mount = if ($MountConfiguration) { $MountConfiguration.Drive } else { $null }
            remote = $RemoteInfo.Remote
            latency = $Latency
            mounted = if ($MountConfiguration) { $true } else { $null }
            storage = $Storage
            lastCheck = $lastCheck
            lastCheckedAt = $checkedAt
            troubleshooting = @("No action required")
        })
        continue
    }

    $ProblemStatus = "Offline"
    $ProblemCategory = "remote_unreachable"
    if ($Output -match "invalid_grant|token.{0,30}expired|expired.{0,30}token") {
        $ProblemStatus = "Token Expired"
        $ProblemCategory = "oauth_expired"
        $ProblemResults.Add("$($RemoteInfo.Name): Token Expired")
        $ExpiredClouds.Add($RemoteInfo.Name)
        $HasAuthProblem = $true
    }
    elseif ($Output -match "unauthorized|authentication failed") {
        $ProblemStatus = "Authentication Failed"
        $ProblemCategory = "authentication_failed"
        $ProblemResults.Add("$($RemoteInfo.Name): Authentication Failed")
        $ExpiredClouds.Add($RemoteInfo.Name)
        $HasAuthProblem = $true
    }
    elseif ($Output -match "\b403\b|permission denied") {
        $ProblemStatus = "Permission Denied"
        $ProblemCategory = "permission_denied"
        $ProblemResults.Add("$($RemoteInfo.Name): Permission Denied")
    }
    elseif ($Output -match "timeout|timed out") {
        $ProblemStatus = "Network Timeout"
        $ProblemCategory = "network_timeout"
        $ProblemResults.Add("$($RemoteInfo.Name): Network Timeout")
        $NeedRecovery = $true
    }
    elseif ($Output -match "token|oauth") {
        $ProblemStatus = "Authentication Problem"
        $ProblemCategory = "authentication_problem"
        $ProblemResults.Add("$($RemoteInfo.Name): Authentication Problem")
        $ExpiredClouds.Add($RemoteInfo.Name)
        $HasAuthProblem = $true
    }
    elseif ($RemoteOK -and $MountConfiguration -and -not $DriveOK) {
        $ProblemStatus = "Mount Missing"
        $ProblemCategory = "mount_missing"
        $ProblemResults.Add("$($RemoteInfo.Name): Mount Missing")
        $NeedRecovery = $true
    }
    else {
        $ProblemStatus = "Offline"
        $ProblemResults.Add("$($RemoteInfo.Name): Offline")
        $NeedRecovery = $true
    }

    $ProblemSummary = Get-ProblemSummary -Name $RemoteInfo.Name -Category $ProblemCategory
    $ProblemDiagnostics = Get-ProblemDiagnostics -Category $ProblemCategory
    $DashboardRemotes.Add([ordered]@{
        name = $RemoteInfo.Name
        backendType = $RemoteInfo.Backend
        status = $ProblemStatus
        accessStatus = if ($RemoteOK) { "available" } else { "unavailable" }
        mountStatus = $mountStatus
        quotaStatus = $quotaStatus
        issue = $ProblemResults[$ProblemResults.Count - 1]
        problemCategory = $ProblemCategory
        problemType = $ProblemDiagnostics.type
        problemSummary = $ProblemSummary
        impact = $ProblemDiagnostics.impact
        suggestedFix = $ProblemDiagnostics.suggestedFix
        severity = $ProblemDiagnostics.severity
        mount = if ($MountConfiguration) { $MountConfiguration.Drive } else { $null }
        remote = $RemoteInfo.Remote
        latency = if ($RemoteOK) { $Latency } else { $null }
        mounted = $DriveOK
        storage = $Storage
        lastCheck = $lastCheck
        lastCheckedAt = $checkedAt
        troubleshooting = @(Get-TroubleshootingSteps -Category $ProblemCategory)
    })
}

# Carry forward only observations from the same configured remote.
$previousByName = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
foreach ($previousRemote in $PreviousRemotes) {
    $previousName = Get-ObjectPropertyValue -InputObject $previousRemote -Name "name"
    if ($previousName) { $previousByName[$previousName] = $previousRemote }
}
$currentByName = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
foreach ($remote in $DashboardRemotes) {
    $currentByName[$remote.name] = $remote
    $previousRemote = $previousByName[$remote.name]
    $previousCheck = Get-ObjectPropertyValue -InputObject $previousRemote -Name "lastCheckedAt"
    $previousHealth = Get-ObjectPropertyValue -InputObject $previousRemote -Name "status"
    $remote.lastHealthyAt = if ($remote.status -eq "Healthy") { $remote.lastCheckedAt }
        elseif ($previousHealth -eq "Healthy") { $previousCheck }
        else { Get-ObjectPropertyValue -InputObject $previousRemote -Name "lastHealthyAt" }
    $remote.lastSuccessfulHealthCheckAt = if ($remote.accessStatus -eq "available") { $remote.lastCheckedAt }
        else { Get-ObjectPropertyValue -InputObject $previousRemote -Name "lastSuccessfulHealthCheckAt" }
    $remote.lastSuccessfulMountAt = if ($remote.mountStatus -eq "available") { $remote.lastCheckedAt }
        elseif ($remote.mount -and $remote.mount -eq (Get-ObjectPropertyValue -InputObject $previousRemote -Name "mount")) {
            Get-ObjectPropertyValue -InputObject $previousRemote -Name "lastSuccessfulMountAt"
        }
    $streak = 0
    $priorStreak = Get-ObjectPropertyValue -InputObject $previousRemote -Name "consecutiveFailures"
    if ([int]::TryParse([string]$priorStreak, [ref]$streak) -and $streak -lt 0) { $streak = 0 }
    $remote.consecutiveFailures = if ($remote.status -eq "Healthy") { 0 }
        else { [Math]::Min([long]$streak + 1, [int]::MaxValue) }
    $remote.healthExplanation = if ($remote.status -eq "Healthy") { "Remote access passed the latest probe." }
        elseif ($remote.problemCategory -eq "mount_missing") {
            "Remote access passed, but the configured drive $($remote.mount) was not detected. Review the drive mapping before restarting mounts."
        }
        else { $remote.problemSummary }

    # Record state transitions rather than duplicating the same failure every poll.
    if ($PreviousRemotes.Count -gt 0) {
        if ($previousRemote -and $previousRemote.status -ne $remote.status) {
            if ($remote.status -eq "Healthy") {
                Add-ActivityEvent -Message "$($remote.name) Recovered" -Remote $remote.name
            }
            else {
                Add-ActivityEvent -Message "$($remote.name) $($remote.status)" -Remote $remote.name
                if ($remote.problemCategory -match "^authentication|^oauth") {
                    Add-ActivityEvent -Message "OAuth Recovery Suggested" -Remote $remote.name
                }
            }
        }
        elseif ($remote.problemCategory -match "^authentication|^oauth") {
            $latestRemoteEvent = $Activity |
                Where-Object { $_.remote -eq $remote.name } |
                Select-Object -First 1
            if (-not $latestRemoteEvent -or $latestRemoteEvent.message -ne "OAuth Recovery Suggested") {
                Add-ActivityEvent -Message "OAuth Recovery Suggested" -Remote $remote.name
            }
        }
    }
}

# Unattended recovery is opt-in. Health checks remain monitoring-only by default,
# including scheduled checks invoked with -NoUi.
if ($NeedRecovery -and -not $HasAuthProblem -and $Settings.unattendedRecovery) {
    if (-not (Test-StaleLock -Path $RecoveryLock -MaximumAgeMinutes 5)) {
        New-Item -Path $RecoveryLock -ItemType File -Force | Out-Null

        if ($RecoveryScript -and (Test-Path -LiteralPath $RecoveryScript -PathType Leaf)) {
            Start-Process -FilePath "wscript.exe" `
                -ArgumentList "`"$RecoveryScript`"" `
                -WindowStyle Hidden

            $ProblemResults.Add("")
            $ProblemResults.Add("Automatic Recovery Started")
            Add-ActivityEvent -Message "Automatic Recovery Started"
            Start-Sleep -Seconds 10
        }
        else {
            $ProblemResults.Add("")
            $ProblemResults.Add("Recovery Script Missing")
        }

        Remove-Item -LiteralPath $RecoveryLock -Force -ErrorAction SilentlyContinue
    }
}

# OAuth recovery popup
if ($ExpiredClouds.Count -gt 0 -and -not $NoUi) {
    if (-not (Test-StaleLock -Path $AuthPopupLock -MaximumAgeMinutes 30)) {
        New-Item -Path $AuthPopupLock -ItemType File -Force | Out-Null

        $CloudList = $ExpiredClouds -join "`n"

        try {
            Add-Type -AssemblyName PresentationFramework -ErrorAction Stop

            $Result = [System.Windows.MessageBox]::Show(
                "The following remotes have authentication problems:`n`n$CloudList`n`nOpen Rclone Recovery Center now?",
                "Rclone Monitor",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning
            )

            if ($Result -eq [System.Windows.MessageBoxResult]::Yes -and
                (Test-Path -LiteralPath $OAuthRepairScript -PathType Leaf)) {
                Start-Process -FilePath "wscript.exe" `
                    -ArgumentList "`"$OAuthRepairScript`"" `
                    -WindowStyle Hidden
            }
        }
        catch {
            $ProblemResults.Add("OAuth popup could not be displayed")
        }

        Start-Job -ArgumentList $AuthPopupLock -ScriptBlock {
            param($LockPath)
            Start-Sleep -Seconds 1800
            Remove-Item -LiteralPath $LockPath -Force -ErrorAction SilentlyContinue
        } | Out-Null
    }
}

function Get-LogEventDetails {
    param(
        [Parameter(Mandatory)]
        [string]$Line,

        [Parameter(Mandatory)]
        [string]$Remote,

        [Parameter(Mandatory)]
        [DateTime]$Timestamp
    )

    $severity = "Information"
    $category = "Informational"
    $summary = "$Remote reported an informational Rclone event."

    if ($Line -match "invalid_grant|token.{0,30}expired|expired.{0,30}token|authentication failed|unauthorized|permission denied|\b403\b|remote.{0,40}unreachable|unreachable.{0,40}remote|mountpoint.{0,80}(didn't become available|didn't became available|did not become available|not available|unavailable|failed)|mount.{0,40}(missing|not available|unavailable|failed)|drive.{0,40}(missing|not available|unavailable)") {
        $severity = "Critical"
        if ($Line -match "invalid_grant|token.{0,30}expired|expired.{0,30}token") {
            $category = "OAuth token"
            $summary = "$Remote is offline because its OAuth token may have expired."
        }
        elseif ($Line -match "authentication failed|unauthorized") {
            $category = "Authentication"
            $summary = "$Remote may need authentication recovery."
        }
        elseif ($Line -match "permission denied|\b403\b") {
            $category = "Permission"
            $summary = "$Remote reported an access or permission failure."
        }
        elseif ($Line -match "mount|drive") {
            $category = "Mount"
            $summary = "$Remote is unavailable because its mount is missing or unavailable."
        }
        else {
            $category = "Remote unreachable"
            $summary = "$Remote is unreachable."
        }
    }
    elseif ($Line -match "\bFATAL\b") {
        $severity = "Critical"
        $category = "Rclone failure"
        $summary = "$Remote reported a fatal Rclone failure."
    }
    elseif ($Line -match "symlink.{0,60}not supported|not supported.{0,60}symlink|symbolic link.{0,60}not supported") {
        $category = "Symlink compatibility"
        $summary = "$Remote reported an unsupported symlink; this does not indicate an outage."
    }
    elseif ($Line -match "quota.{0,30}(exceeded|full|limit)|insufficient storage|no space left|storage limit reached") {
        $severity = "Warning"
        $category = "Quota"
        $summary = "$Remote reported a storage limit. Open the remote's quota details before retrying writes."
    }
    elseif ($Line -match "connection refused|connection reset|no such host|network is unreachable|temporary failure in name resolution") {
        $severity = "Warning"
        $category = "Network"
        $summary = "$Remote reported a network or DNS failure. Run a health check to verify remote access."
    }
    elseif ($Line -match "\b(?:copied|uploaded|transferred)\b.{0,60}\b(?:completed|successfully)\b|\bmount.{0,40}successfully mounted\b") {
        $severity = "Success"
        $category = "Successful operation"
        $summary = "$Remote reported a successful Rclone operation."
    }
    elseif ($Line -match "timeout|timed out|retry(?:ing|ies)?|retry attempt|degraded connectivity|connectivity.{0,30}degraded|WARN(ING)?|\bERROR\b") {
        $severity = "Warning"
        if ($Line -match "timeout|timed out") {
            $category = "Network timeout"
            $summary = "$Remote encountered a network timeout."
        }
        elseif ($Line -match "retry") {
            $category = "Retry"
            $summary = "$Remote is retrying a cloud operation."
        }
        elseif ($Line -match "degraded|connectivity") {
            $category = "Degraded connectivity"
            $summary = "$Remote has degraded network connectivity."
        }
        else {
            $category = "Rclone warning"
            $summary = "$Remote reported a warning; review the raw message."
        }
    }
    elseif ($Line -match "vfs cache.{0,80}(clean|cleanup)|cache.{0,80}(clean|cleanup)|upload(?:ed)?\b.{0,60}(complete|completed|success)|\b(?:copied|uploaded)\b.{0,60}\b(?:complete|completed|successfully)\b|mount.{0,60}(started|stopped|starting|stopping|mounted|unmounted)|(?:started|stopped).{0,40}mount|background.{0,40}(maintenance|cleanup|task)|\bmaintenance\b") {
        $category = "Routine maintenance"
        $summary = "Routine maintenance activity detected."
    }
    elseif ($Line -match "\bINFO\b.*(?:cache|upload|mount|background|maintenance)") {
        $category = "Routine maintenance"
        $summary = "Routine maintenance activity detected."
    }

    return [ordered]@{
        severity = $severity
        category = $category
        timestamp = $Timestamp.ToString("o")
        remote = $Remote
        rawMessage = $Line.Trim()
        summary = $summary
    }
}

# Read recent Rclone events from the discovered remotes' mount logs.
$LogFiles = [System.Collections.Generic.List[object]]::new()
$AmbiguousLogFileNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$UsedLogFileNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($RemoteInfo in $RemoteDefinitions) {
    $mountConfiguration = if ($MountsByRemote.ContainsKey($RemoteInfo.Name)) {
        $MountsByRemote[$RemoteInfo.Name]
    }
    else {
        $null
    }
    $configuredLogFile = if ($mountConfiguration) { $mountConfiguration.LogFile } else { "" }
    $logFileName = Get-RcloneLogFileName -RemoteName $RemoteInfo.Name -ConfiguredFileName $configuredLogFile
    if (-not $UsedLogFileNames.Add($logFileName)) {
        [void]$AmbiguousLogFileNames.Add($logFileName)
        Write-Warning "Skipping a shared remote log name. Set distinct logFile values in mounts.json."
        continue
    }
    $LogFiles.Add(@{
        Name = $RemoteInfo.Name
        File = $logFileName
    })
}
$RecentLogEvents = [System.Collections.Generic.List[object]]::new()
$SeenLogEvents = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
foreach ($log in $LogFiles) {
    if ($AmbiguousLogFileNames.Contains([System.IO.Path]::GetFileName($log.File))) { continue }
    $logPath = Join-Path $LogDirectory $log.File
    if (-not (Test-Path -LiteralPath $logPath -PathType Leaf)) {
        continue
    }

    try {
        $logLines = Get-Content -LiteralPath $logPath -Tail 500 -ErrorAction Stop |
            Where-Object { $_ -match "\b(DEBUG|INFO|NOTICE|WARN|WARNING|ERROR|FATAL)\b" }

        foreach ($line in $logLines) {
            $logTimestamp = (Get-Item -LiteralPath $logPath).LastWriteTime
            if ($line -match "^(?<timestamp>\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})") {
                try {
                    $logTimestamp = [DateTime]::ParseExact(
                        $Matches.timestamp,
                        "yyyy/MM/dd HH:mm:ss",
                        [Globalization.CultureInfo]::InvariantCulture
                    )
                }
                catch {
                    Write-Warning "Could not parse a timestamp in $($log.File); using the log file time."
                }
            }

            $safeLine = Protect-DiagnosticText -Text $line
            $event = Get-LogEventDetails -Line $safeLine -Remote $log.Name -Timestamp $logTimestamp
            $normalizedMessage = $safeLine.Trim() -replace "^\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2}\s+", ""
            $eventKey = "$($log.Name)|$($event.severity)|$normalizedMessage"
            if ($SeenLogEvents.ContainsKey($eventKey)) {
                $group = $SeenLogEvents[$eventKey]
                $group.count = [int]$group.count + 1
                if ((ConvertTo-ControlCenterDateTime -Value $event.timestamp) -gt
                    (ConvertTo-ControlCenterDateTime -Value $group.lastObserved)) {
                    $group.lastObserved = $event.timestamp
                }
                if ((ConvertTo-ControlCenterDateTime -Value $event.timestamp) -lt
                    (ConvertTo-ControlCenterDateTime -Value $group.firstSeen)) {
                    $group.firstSeen = $event.timestamp
                }
            }
            else {
                $event.count = 1
                $event.firstSeen = $event.timestamp
                $event.lastObserved = $event.timestamp
                $event.fingerprint = $normalizedMessage
                $event.resolved = $false
                $RecentLogEvents.Add($event)
                $SeenLogEvents[$eventKey] = $event
            }

        }
    }
    catch {
        Write-Warning "Could not read Rclone log $($log.File): $($_.Exception.Message)"
    }
}

$AllSortedLogEvents = @(
    $RecentLogEvents |
        Sort-Object { ConvertTo-ControlCenterDateTime -Value $_.timestamp } -Descending
)
$AllSortedLogEvents | ForEach-Object { $_.timestamp = $_.lastObserved }
$SortedLogEvents = @($AllSortedLogEvents | Select-Object -First 20)

$CheckCompletedAt = (Get-Date).ToString("o")
foreach ($event in $AllSortedLogEvents) {
    $currentRemote = $currentByName[$event.remote]
    if (-not $currentRemote -or $event.severity -notin @("Critical", "Warning")) { continue }
    $eventTime = ConvertTo-ControlCenterDateTime -Value $event.timestamp
    $observedAt = ConvertTo-ControlCenterDateTime -Value $currentRemote.lastCheckedAt
    if (-not $eventTime -or -not $observedAt -or $observedAt -lt $eventTime) { continue }
    $verified = switch ($event.category) {
        "Mount" { $currentRemote.mountStatus -eq "available" }
        "Quota" { $false }
        "Rclone warning" { $currentRemote.status -eq "Healthy" }
        "Rclone failure" { $currentRemote.status -eq "Healthy" }
        default { $currentRemote.accessStatus -eq "available" }
    }
    if ($verified) {
        $event.resolved = $true
        $event.resolvedAt = $CheckCompletedAt
    }
}

$CriticalLogEvents = @($AllSortedLogEvents | Where-Object { $_.severity -eq "Critical" -and $_.resolved -ne $true })
$WarningLogEvents = @($AllSortedLogEvents | Where-Object { $_.severity -eq "Warning" -and $_.resolved -ne $true })
$InformationLogEvents = @($AllSortedLogEvents | Where-Object { $_.severity -eq "Information" })
$LatestCriticalLogEvent = $CriticalLogEvents | Select-Object -First 1
$LatestWarningLogEvent = $WarningLogEvents | Select-Object -First 1
$LatestInformationLogEvent = $InformationLogEvents | Select-Object -First 1
$LatestLogEvent = $LatestCriticalLogEvent

$HistoryByKey = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
foreach ($event in $PreviousLogEvents) {
    if (-not $event) {
        continue
    }
    $fingerprint = Get-ObjectPropertyValue -InputObject $event -Name "fingerprint"
    if (-not $fingerprint) {
        $fingerprint = [string]$event.rawMessage -replace "^\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2}\s+", ""
    }
    $historyKey = "$($event.remote)|$($event.severity)|$fingerprint"
    if (-not $HistoryByKey.ContainsKey($historyKey)) {
        $timestamp = Get-ObjectPropertyValue -InputObject $event -Name "timestamp" -DefaultValue $CheckCompletedAt
        $firstSeen = Get-ObjectPropertyValue -InputObject $event -Name "firstSeen" -DefaultValue $timestamp
        $lastObserved = Get-ObjectPropertyValue -InputObject $event -Name "lastObserved" -DefaultValue $timestamp
        $HistoryByKey.Add($historyKey, [ordered]@{
            severity = $event.severity
            category = $event.category
            timestamp = $timestamp
            firstSeen = $firstSeen
            lastObserved = $lastObserved
            count = [Math]::Max(1, [int](Get-ObjectPropertyValue -InputObject $event -Name "count" -DefaultValue 1))
            remote = $event.remote
            rawMessage = $event.rawMessage
            summary = $event.summary
            fingerprint = $fingerprint
            resolved = [bool](Get-ObjectPropertyValue -InputObject $event -Name "resolved" -DefaultValue $false)
            resolvedAt = Get-ObjectPropertyValue -InputObject $event -Name "resolvedAt"
        })
    }
}
foreach ($event in $AllSortedLogEvents) {
    $historyKey = "$($event.remote)|$($event.severity)|$($event.fingerprint)"
    if ($HistoryByKey.ContainsKey($historyKey)) {
        $historyEvent = $HistoryByKey[$historyKey]
        $historyEvent.count = [Math]::Max([int]$historyEvent.count, [int]$event.count)
        if ((ConvertTo-ControlCenterDateTime -Value $event.firstSeen) -lt
            (ConvertTo-ControlCenterDateTime -Value $historyEvent.firstSeen)) {
            $historyEvent.firstSeen = $event.firstSeen
        }
        if ((ConvertTo-ControlCenterDateTime -Value $event.lastObserved) -gt
            (ConvertTo-ControlCenterDateTime -Value $historyEvent.lastObserved)) {
            $historyEvent.lastObserved = $event.lastObserved
            $historyEvent.timestamp = $event.lastObserved
        }
        $historyEvent.resolved = $event.resolved
        $eventResolvedAt = Get-ObjectPropertyValue -InputObject $event -Name "resolvedAt"
        if ($eventResolvedAt) {
            $historyEvent.resolvedAt = $eventResolvedAt
        }
        else {
            $historyEvent.resolvedAt = $null
        }
    }
    else {
        $HistoryByKey.Add($historyKey, $event)
    }
}
$LogHistory = @(
    $HistoryByKey.Values |
        Sort-Object { ConvertTo-ControlCenterDateTime -Value $_.lastObserved } -Descending |
        Select-Object -First 100
)

foreach ($logEvent in @($SortedLogEvents |
        Where-Object { $_.severity -in @("Critical", "Warning") -and $_.resolved -ne $true } |
        Sort-Object { ConvertTo-ControlCenterDateTime -Value $_.timestamp })) {
    $existingEvent = $Activity |
        Where-Object { $_.remote -eq $logEvent.remote -and $_.message -eq $logEvent.summary } |
        Select-Object -First 1
    if (-not $existingEvent) {
        Add-ActivityEvent -Message $logEvent.summary `
            -Remote $logEvent.remote `
            -Severity $logEvent.severity `
        -Timestamp (ConvertTo-ControlCenterDateTime -Value $logEvent.timestamp)
    }
}

$LogCategory = "None"
$LogSummary = "All systems operating normally."
$LogMessage = $null
$LogRemote = $null
$LogTimestamp = $null
if ($LatestCriticalLogEvent) {
    $LogCategory = $LatestCriticalLogEvent.category
    $LogSummary = $LatestCriticalLogEvent.summary
    $LogMessage = $LatestCriticalLogEvent.rawMessage
    $LogRemote = $LatestCriticalLogEvent.remote
    $LogTimestamp = $LatestCriticalLogEvent.timestamp
}
elseif ($LatestWarningLogEvent) {
    $LogSummary = "Recent warnings are listed in the activity timeline."
}
elseif ($LatestInformationLogEvent -and $LatestInformationLogEvent.category -eq "Routine maintenance") {
    $LogSummary = "Routine maintenance activity detected."
}

$HealthPercentage = if ($Total -gt 0) {
    [Math]::Round(($Healthy / [double]$Total) * 100, 1)
}
else {
    0
}
$ProblemRemotes = @($DashboardRemotes | Where-Object { $_.status -ne "Healthy" })
$LowStorageRemote = $DashboardRemotes |
    Where-Object {
        $_.status -eq "Healthy" -and
        $_.storage -and
        $_.storage.consistent -and
        $_.storage.total -gt 0 -and
        (($_.storage.free / [double]$_.storage.total) -le 0.1)
    } |
    Select-Object -First 1
$RecentAuthenticationFailure = $LatestLogEvent -and
    $LatestLogEvent.severity -eq "Critical" -and
    $LatestLogEvent.category -in @("OAuth token", "Authentication")

if ($Total -eq 0) {
    $Insight = "No configured Rclone remotes were found."
}
elseif ($Healthy -eq $Total) {
    if ($LowStorageRemote) {
        $Insight = "$($LowStorageRemote.name) storage capacity is running low."
    }
    elseif ($RecentAuthenticationFailure) {
        $Insight = "Recent failures suggest authentication issues."
    }
    else {
        $Insight = "All cloud services are healthy."
    }
}
elseif ($HasAuthProblem) {
    $Insight = "$($ExpiredClouds[0]) requires OAuth reauthentication."
}
elseif ($ProblemRemotes.Count -eq 1) {
    $Insight = "$($ProblemRemotes[0].name) is offline."
}
else {
    $Insight = "One or more cloud services are offline."
}

Add-ActivityEvent -Message "Health Check Completed"

$DashboardData = [ordered]@{
    schemaVersion = 2
    initialState = if ($Total -eq 0) { "empty-inventory" } else { $null }
    inventoryStale = $false
    snapshotStale = $false
    discoveryError = $null
    discoveryAttemptAt = $CheckCompletedAt
    lastSuccessfulInventoryAt = $CheckCompletedAt
    healthy = $Healthy
    issues = $Total - $Healthy
    total = $Total
    healthPercentage = $HealthPercentage
    healthScore = if ($Total -gt 0) { "$Healthy/$Total Online" } else { "No remotes" }
    insight = $Insight
    lastCheck = (Get-Date).ToString("HH:mm:ss")
    checkedAt = $CheckCompletedAt
    remotes = $DashboardRemotes
    logAnalysis = [ordered]@{
        latestError = $LogMessage
        category = $LogCategory
        timestamp = $LogTimestamp
        remote = $LogRemote
        summary = $LogSummary
        latestEvent = $LatestLogEvent
        latestCriticalEvent = $LatestCriticalLogEvent
        latestWarningEvent = $LatestWarningLogEvent
        latestInformationEvent = $LatestInformationLogEvent
        recentEvents = $SortedLogEvents
        history = $LogHistory
    }
    activity = $Activity
    recovery = if (Test-Path -LiteralPath $RecoveryStateFile -PathType Leaf) {
        try {
            Get-Content -LiteralPath $RecoveryStateFile -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            Write-Warning "Could not read recovery state."
            $null
        }
    }
    else {
        $null
    }
}

Write-AtomicJsonFile -Path $StatusFile -Value $DashboardData -Depth 20

$ToastEnabled = $false
if (-not $NoUi) {
    try {
        Import-Module BurntToast -ErrorAction Stop
        $ToastEnabled = $true
    }
    catch {
        Write-Warning "Desktop notification module unavailable; dashboard status was still updated."
    }
}

if (-not $NoUi) {
    $Fingerprint = ($DashboardRemotes | ForEach-Object { "$($_.name)=$($_.status)" }) -join "|"
    $PreviousFingerprint = $null

    if (Test-Path -LiteralPath $NotificationStateFile -PathType Leaf) {
        try {
            $PreviousFingerprint = (Get-Content -LiteralPath $NotificationStateFile -Raw -Encoding UTF8 | ConvertFrom-Json).fingerprint
        }
        catch {
            Write-Warning "Could not read notification state; a notification may be repeated."
        }
    }

    if ($ToastEnabled -and $Total -gt 0 -and $Fingerprint -ne $PreviousFingerprint) {
        try {
            if ($Healthy -eq $Total) {
                New-BurntToastNotification `
                    -AppLogo $SuccessIcon `
                    -Text "All Cloud Drives Online", "$Total of $Total cloud drives connected successfully."
            }
            elseif ($HasAuthProblem) {
                $Body = $ProblemResults -join "`n"
                New-BurntToastNotification `
                    -AppLogo $ErrorIcon `
                    -Text "$Healthy/$Total Cloud Drives Online", $Body
            }
            else {
                $Body = $ProblemResults -join "`n"
                New-BurntToastNotification `
                    -AppLogo $WarningIcon `
                    -Text "$Healthy/$Total Cloud Drives Online", $Body
            }
        }
        catch {
            Write-Warning "Could not display a desktop notification: $($_.Exception.Message)"
        }
    }

    try {
        Write-AtomicJsonFile -Path $NotificationStateFile -Value @{ fingerprint = $Fingerprint }
    }
    catch {
        Write-Warning "Could not save notification state: $($_.Exception.Message)"
    }
}
