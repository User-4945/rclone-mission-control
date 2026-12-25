param(
    [ValidateRange(1024, 65535)]
    [int]$Port = 8080,

    [string]$StartupDirectory = [Environment]::GetFolderPath("Startup")
)

$ErrorActionPreference = "Stop"

$DashboardFile = Join-Path $PSScriptRoot "dashboard.html"
$StatusFile = Join-Path $PSScriptRoot "status.json"
$FaviconFile = Join-Path $PSScriptRoot "favicon.svg"
$HealthScript = Join-Path $PSScriptRoot "check-rclone.ps1"
$MountRestartScript = Join-Path $PSScriptRoot "mount-clouds.ps1"
$OAuthRecoveryScript = Join-Path $PSScriptRoot "oauth-repair.vbs"
$OAuthReconnectScript = Join-Path $PSScriptRoot "oauth-reconnect.ps1"
$RecoveryStateFile = Join-Path $PSScriptRoot "recovery-state.json"
$CommonScript = Join-Path $PSScriptRoot "rclone-common.ps1"
$MountPreferencesScript = Join-Path $PSScriptRoot "mount-preferences.ps1"
if (-not (Test-Path -LiteralPath $CommonScript -PathType Leaf)) {
    throw "Rclone helper module not found: $CommonScript"
}
. $CommonScript
if (-not (Test-Path -LiteralPath $MountPreferencesScript -PathType Leaf)) {
    throw "Mount preference module not found: $MountPreferencesScript"
}
. $MountPreferencesScript
$Settings = Get-ControlCenterSettings -ProjectRoot $PSScriptRoot
$HealthScheduleStartedAt = Get-Date
$HealthScheduleJob = $null

$listener = [System.Net.HttpListener]::new()
$listener.Prefixes.Add("http://localhost:$Port/")

function Get-NextAutomaticCheckAt {
    $elapsedMinutes = ((Get-Date) - $HealthScheduleStartedAt).TotalMinutes
    $nextInterval = [Math]::Floor($elapsedMinutes / 10) + 1
    return $HealthScheduleStartedAt.AddMinutes($nextInterval * 10).ToString("o")
}

function Send-Response {
    param(
        [Parameter(Mandatory)]
        [System.Net.HttpListenerContext]$Context,

        [Parameter(Mandatory)]
        [int]$StatusCode,

        [Parameter(Mandatory)]
        [string]$ContentType,

        [Parameter(Mandatory)]
        [string]$Body
    )

    $buffer = [Text.Encoding]::UTF8.GetBytes($Body)
    $Context.Response.StatusCode = $StatusCode
    $Context.Response.ContentType = $ContentType
    $Context.Response.ContentLength64 = $buffer.Length
    $Context.Response.OutputStream.Write($buffer, 0, $buffer.Length)
    $Context.Response.Close()
}

function Get-RecoveryState {
    if (-not (Test-Path -LiteralPath $RecoveryStateFile -PathType Leaf)) {
        return $null
    }

    try {
        return (Get-Content -LiteralPath $RecoveryStateFile -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        Write-Warning "Could not read the recovery state file."
        return [pscustomobject]@{
            action = "recovery"
            state = "failed"
            message = "Recovery state could not be read."
            updatedAt = (Get-Date).ToString("o")
        }
    }
}

function ConvertTo-OrderedMap {
    param([Parameter(Mandatory)][object]$InputObject)

    $map = [ordered]@{}
    if ($InputObject -is [System.Collections.IDictionary]) {
        foreach ($key in $InputObject.Keys) {
            $map[[string]$key] = $InputObject[$key]
        }
    }
    else {
        foreach ($property in $InputObject.PSObject.Properties) {
            $map[$property.Name] = $property.Value
        }
    }
    return $map
}

function New-InitialStatus {
    param(
        [Parameter(Mandatory)]
        [string]$InitialState,

        [object[]]$Remotes = @(),

        [string]$DiscoveryError
    )

    $now = (Get-Date).ToString("o")
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($remote in $Remotes) {
        $rows.Add([ordered]@{
            name = $remote.Name
            backendType = $remote.Backend
            remote = $remote.Remote
            status = "Unchecked"
            accessStatus = "unchecked"
            mount = $null
            mounted = $null
            mountStatus = "unassigned"
            quotaStatus = "unchecked"
            storage = $null
            lastCheck = $null
            lastCheckedAt = $null
            problemCategory = $null
            problemSummary = $null
            suggestedFix = $null
            severity = "Information"
            troubleshooting = @()
        })
    }

    $hasRemotes = $rows.Count -gt 0
    $initialInsight = switch ($InitialState) {
        "missing-rclone" { "Install Rclone or configure its executable path to begin monitoring." }
        "empty-inventory" { "No remotes are configured. Add a remote to get started." }
        "first-check-in-progress" { "The first health check is in progress." }
        default { "Remote discovery is unavailable. The inventory will be retried." }
    }

    return [ordered]@{
        schemaVersion = 2
        initialState = $InitialState
        inventoryStale = [bool]$DiscoveryError
        snapshotStale = [bool]$DiscoveryError
        discoveryError = Protect-DiagnosticText -Text $DiscoveryError
        discoveryAttemptAt = $now
        inventoryCheckedAt = if (-not $DiscoveryError) { $now } else { $null }
        lastSuccessfulInventoryAt = if (-not $DiscoveryError) { $now } else { $null }
        checkedAt = $null
        lastCheck = $null
        healthy = 0
        issues = 0
        total = $rows.Count
        unchecked = $rows.Count
        healthPercentage = $null
        healthScore = if ($hasRemotes) { "Awaiting first check" } else { "No remotes" }
        insight = $initialInsight
        remotes = $rows
        logAnalysis = [ordered]@{
            summary = "No diagnostic events recorded yet."
            recentEvents = @()
            history = @()
        }
        activity = @()
        recovery = Get-RecoveryState
    }
}

function Protect-StatusDiagnostics {
    param([Parameter(Mandatory)][object]$Status)

    foreach ($remote in @($Status.remotes)) {
        if (-not $remote) {
            continue
        }
        foreach ($field in @("issue", "problemSummary", "impact", "suggestedFix")) {
            $property = $remote.PSObject.Properties[$field]
            if ($property -and $property.Value -is [string]) {
                $property.Value = Protect-DiagnosticText -Text $property.Value
            }
        }
    }

    $analysis = Get-ObjectPropertyValue -InputObject $Status -Name "logAnalysis"
    if ($analysis) {
        foreach ($field in @("latestError", "summary")) {
            $property = $analysis.PSObject.Properties[$field]
            if ($property -and $property.Value -is [string]) {
                $property.Value = Protect-DiagnosticText -Text $property.Value
            }
        }
        foreach ($collectionName in @("recentEvents", "history")) {
            $events = Get-ObjectPropertyValue -InputObject $analysis -Name $collectionName
            foreach ($logEvent in @($events)) {
                if (-not $logEvent) {
                    continue
                }
                foreach ($field in @("rawMessage", "message")) {
                    $property = $logEvent.PSObject.Properties[$field]
                    if ($property -and $property.Value -is [string]) {
                        $property.Value = Protect-DiagnosticText -Text $property.Value
                    }
                }
            }
        }
    }

    foreach ($activityItem in @($Status.activity)) {
        if (-not $activityItem) {
            continue
        }
        $property = $activityItem.PSObject.Properties["message"]
        if ($property -and $property.Value -is [string]) {
            $property.Value = Protect-DiagnosticText -Text $property.Value
        }
    }
    if ($Status.recovery -and $Status.recovery.message) {
        $Status.recovery.message = Protect-DiagnosticText -Text $Status.recovery.message
    }

    return $Status
}

function Get-CurrentDashboardStatus {
    $storedStatus = $null
    if (Test-Path -LiteralPath $StatusFile -PathType Leaf) {
        try {
            $storedStatus = ConvertTo-OrderedMap -InputObject (
                Get-Content -LiteralPath $StatusFile -Raw -Encoding UTF8 |
                    ConvertFrom-Json -ErrorAction Stop
            )
        }
        catch {
            Write-Warning "Could not read the status snapshot; serving a first-check state."
        }
    }

    $currentRcloneExe = Resolve-RcloneExecutable -ProjectRoot $PSScriptRoot -Settings $Settings
    if (-not $currentRcloneExe) {
        if (-not $storedStatus) {
            return (New-InitialStatus -InitialState "missing-rclone")
        }
        $storedStatus.initialState = if ($storedStatus.remotes.Count -gt 0) { "inventory-stale" } else { "missing-rclone" }
        $storedStatus.inventoryStale = $true
        $storedStatus.snapshotStale = $true
        $storedStatus.discoveryError = "Rclone executable is unavailable."
        $storedStatus.recovery = Get-RecoveryState
        return (Protect-StatusDiagnostics -Status $storedStatus)
    }

    try {
        $discoveredRemotes = @(Get-ConfiguredRemotes -RcloneExecutable $currentRcloneExe)
    }
    catch {
        $safeError = Protect-DiagnosticText -Text $_.Exception.Message
        if (-not $storedStatus) {
            $storedStatus = New-InitialStatus -InitialState "inventory-stale" -DiscoveryError $safeError
        }
        $storedStatus.initialState = "inventory-stale"
        $storedStatus.inventoryStale = $true
        $storedStatus.snapshotStale = $true
        $storedStatus.discoveryError = $safeError
        $storedStatus.discoveryAttemptAt = (Get-Date).ToString("o")
        $storedStatus.recovery = Get-RecoveryState
        return (Protect-StatusDiagnostics -Status $storedStatus)
    }

    $mountsByRemote = Get-ConfiguredMounts -ProjectRoot $PSScriptRoot -Remotes $discoveredRemotes
    if (-not $storedStatus) {
        $initialState = if ($discoveredRemotes.Count -eq 0) { "empty-inventory" } else { "first-check-in-progress" }
        $storedStatus = New-InitialStatus -InitialState $initialState -Remotes $discoveredRemotes
    }

    $existingByName = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    foreach ($remote in @($storedStatus.remotes)) {
        if ($remote.name) {
            $existingByName[$remote.name] = ConvertTo-OrderedMap -InputObject $remote
        }
    }

    $currentRows = [System.Collections.Generic.List[object]]::new()
    foreach ($remoteInfo in $discoveredRemotes) {
        $mount = if ($mountsByRemote.ContainsKey($remoteInfo.Name)) {
            $mountsByRemote[$remoteInfo.Name]
        }
        else {
            $null
        }
        if ($existingByName.ContainsKey($remoteInfo.Name)) {
            $row = $existingByName[$remoteInfo.Name]
            $row.remote = $remoteInfo.Remote
            $row.backendType = $remoteInfo.Backend
            if ($mount) {
                $driveChanged = $row.mount -and $row.mount -ne $mount.Drive
                $row.mount = $mount.Drive
                $row.autoMount = [bool]$mount.AutoMount
                if ($driveChanged) {
                    $row.mounted = $null
                    $row.mountStatus = "unchecked"
                }
                elseif (-not $row.mountStatus) {
                    $row.mountStatus = if ($row.mounted -eq $true) { "available" } else { "unchecked" }
                }
            }
            else {
                $row.mount = $null
                $row.autoMount = $false
                $row.mounted = $null
                $row.mountStatus = "unassigned"
            }
        }
        else {
            $row = [ordered]@{
                name = $remoteInfo.Name
                backendType = $remoteInfo.Backend
                remote = $remoteInfo.Remote
                status = "Unchecked"
                accessStatus = "unchecked"
                mount = if ($mount) { $mount.Drive } else { $null }
                autoMount = [bool]($mount -and $mount.AutoMount)
                mounted = $null
                mountStatus = if ($mount) { "unchecked" } else { "unassigned" }
                quotaStatus = "unchecked"
                storage = $null
                lastCheck = $null
                lastCheckedAt = $null
                problemCategory = $null
                problemSummary = $null
                suggestedFix = $null
                severity = "Information"
                troubleshooting = @()
            }
        }
        $currentRows.Add($row)
    }

    $storedStatus.remotes = $currentRows.ToArray()
    $storedStatus.total = $currentRows.Count
    $storedStatus.healthy = @($currentRows | Where-Object { $_.status -eq "Healthy" }).Count
    $storedStatus.unchecked = @($currentRows | Where-Object { $_.status -eq "Unchecked" }).Count
    $storedStatus.issues = @($currentRows | Where-Object { $_.status -notin @("Healthy", "Unchecked") }).Count
    $storedStatus.healthPercentage = if ($storedStatus.unchecked -eq 0 -and $currentRows.Count -gt 0) {
        [Math]::Round(($storedStatus.healthy / [double]$currentRows.Count) * 100, 1)
    }
    else {
        $null
    }
    $storedStatus.healthScore = if ($currentRows.Count -eq 0) {
        "No remotes"
    }
    elseif ($storedStatus.unchecked -gt 0) {
        "$($storedStatus.healthy)/$($currentRows.Count) known; $($storedStatus.unchecked) unchecked"
    }
    else {
        "$($storedStatus.healthy)/$($currentRows.Count) Online"
    }
    $storedStatus.initialState = if ($currentRows.Count -eq 0) {
        "empty-inventory"
    }
    elseif (-not $storedStatus.checkedAt) {
        "first-check-in-progress"
    }
    else {
        $null
    }
    $storedStatus.inventoryStale = $false
    $storedStatus.discoveryError = $null
    $storedStatus.discoveryAttemptAt = (Get-Date).ToString("o")
    $storedStatus.inventoryCheckedAt = $storedStatus.discoveryAttemptAt
    $storedStatus.lastSuccessfulInventoryAt = $storedStatus.inventoryCheckedAt
    $storedStatus.recovery = Get-RecoveryState

    $checkedAt = Get-ObjectPropertyValue -InputObject $storedStatus -Name "checkedAt"
    $snapshotAge = if ($checkedAt) {
        try { (Get-Date) - (ConvertTo-ControlCenterDateTime -Value $checkedAt) } catch { [TimeSpan]::MaxValue }
    }
    else {
        [TimeSpan]::MaxValue
    }
    $storedStatus.snapshotStale = [bool]($checkedAt -and $snapshotAge.TotalMinutes -gt 13)
    $safeStatus = Protect-StatusDiagnostics -Status $storedStatus
    Write-AtomicJsonFile -Path $StatusFile -Value $safeStatus -Depth 20
    return $safeStatus
}

$RecoveryMutexName = "Local\RcloneMissionControlRecovery"

function Test-RecoveryInProgress {
    $state = Get-RecoveryState
    if (-not $state -or $state.state -notin @("started", "awaiting-sign-in", "verifying")) {
        return $false
    }
    if (-not $state.updatedAt) {
        return $true
    }
    try {
        return ((Get-Date) - (ConvertTo-ControlCenterDateTime -Value $state.updatedAt)).TotalMinutes -lt 60
    }
    catch {
        return $true
    }
}

function Start-OperatorRecovery {
    param(
        [Parameter(Mandatory)]
        [ValidateSet("mount-restart", "oauth-reconnect")]
        [string]$Action,

        [string]$RemoteName,

        [AllowEmptyCollection()]
        [object[]]$PreviousMounts = @()
    )

    $mutex = [System.Threading.Mutex]::new($false, $RecoveryMutexName)
    $ownsMutex = $false
    $mountPlanPath = $null
    $workerStarted = $false
    try {
        $ownsMutex = $mutex.WaitOne(0)
        if (-not $ownsMutex -or (Test-RecoveryInProgress)) {
            throw [System.InvalidOperationException]::new("Another recovery action is already running.")
        }

        $currentRcloneExe = Resolve-RcloneExecutable -ProjectRoot $PSScriptRoot -Settings $Settings
        if (-not $currentRcloneExe) {
            throw [System.InvalidOperationException]::new("Rclone executable is unavailable.")
        }
        $remotes = @(Get-ConfiguredRemotes -RcloneExecutable $currentRcloneExe)
        $selectedRemote = $null
        if ($Action -eq "oauth-reconnect") {
            $selectedRemote = $remotes |
                Where-Object { [string]::Equals($_.Name, $RemoteName, [System.StringComparison]::Ordinal) } |
                Select-Object -First 1
            if (-not $selectedRemote) {
                throw [System.ArgumentException]::new("The recovery target is not in the current Rclone inventory.")
            }
        }
        else {
            $mounts = Get-ConfiguredMounts -ProjectRoot $PSScriptRoot -Remotes $remotes
            if ($mounts.Count -eq 0 -and $PreviousMounts.Count -eq 0) {
                throw [System.InvalidOperationException]::new("No managed drive mappings are configured.")
            }
            if (-not (Test-Path -LiteralPath $MountRestartScript -PathType Leaf)) {
                throw "Mount recovery script not found: $MountRestartScript"
            }
        }

        $actionId = [Guid]::NewGuid().ToString()
        if ($Action -eq "mount-restart" -and $PreviousMounts.Count -gt 0) {
            $mountPlanPath = Join-Path $PSScriptRoot "recovery-mount-plan-$actionId.json"
            Write-AtomicJsonFile -Path $mountPlanPath -Value ([ordered]@{
                actionId = $actionId
                mounts = @($PreviousMounts)
            }) -Depth 10
        }
        $recovery = [ordered]@{
            actionId = $actionId
            action = $Action
            remote = if ($selectedRemote) { $selectedRemote.Name } else { $null }
            state = "started"
            message = if ($Action -eq "oauth-reconnect") {
                "Starting OAuth reconnect."
            }
            else {
                "Mount restart started."
            }
            startedAt = (Get-Date).ToString("o")
            updatedAt = (Get-Date).ToString("o")
            verifiedAt = $null
        }
        Write-AtomicJsonFile -Path $RecoveryStateFile -Value $recovery

        $mutex.ReleaseMutex()
        $ownsMutex = $false
        try {
            if ($Action -eq "oauth-reconnect") {
                if (-not (Test-Path -LiteralPath $OAuthReconnectScript -PathType Leaf)) {
                    throw "OAuth recovery worker not found: $OAuthReconnectScript"
                }
                $escapedRemote = $selectedRemote.Name.Replace('"', '\"')
                Start-Process -FilePath "powershell.exe" `
                    -ArgumentList "-NoLogo -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$OAuthReconnectScript`" -RemoteName `"$escapedRemote`" -RecoveryId $actionId" `
                    -WorkingDirectory $PSScriptRoot `
                    -WindowStyle Hidden | Out-Null
                $workerStarted = $true
            }
            else {
                $mountPlanArgument = if ($mountPlanPath) {
                    " -PreviousMountPlanPath `"$mountPlanPath`""
                }
                else { "" }
                Start-Process -FilePath "powershell.exe" `
                    -ArgumentList "-NoLogo -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$MountRestartScript`" -RecoveryId $actionId$mountPlanArgument" `
                    -WorkingDirectory $PSScriptRoot `
                    -WindowStyle Hidden | Out-Null
                $workerStarted = $true
            }
        }
        catch {
            if ($mountPlanPath -and (Test-Path -LiteralPath $mountPlanPath -PathType Leaf)) {
                Remove-Item -LiteralPath $mountPlanPath -Force -ErrorAction SilentlyContinue
            }
            $recovery.state = "failed"
            $recovery.message = Protect-DiagnosticText -Text $_.Exception.Message
            $recovery.updatedAt = (Get-Date).ToString("o")
            Write-AtomicJsonFile -Path $RecoveryStateFile -Value $recovery
            throw
        }

        return [ordered]@{
            ok = $true
            actionId = $actionId
            message = if ($Action -eq "oauth-reconnect") {
                "OAuth reconnect started. Complete sign-in when prompted."
            }
            else {
                "Mount restart started. The result will be verified."
            }
        }
    }
    finally {
        if (-not $workerStarted -and $mountPlanPath -and
            (Test-Path -LiteralPath $mountPlanPath -PathType Leaf)) {
            Remove-Item -LiteralPath $mountPlanPath -Force -ErrorAction SilentlyContinue
        }
        if ($ownsMutex) {
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

function Read-JsonRequestBody {
    param([Parameter(Mandatory)][System.Net.HttpListenerContext]$Context)

    if ($Context.Request.ContentLength64 -gt 65536) {
        throw [System.ArgumentException]::new("Request body exceeds the allowed size.")
    }
    if ($Context.Request.ContentType -notmatch '^application/json(?:\s*;|$)') {
        throw [System.ArgumentException]::new("A JSON request body is required.")
    }

    $reader = [System.IO.StreamReader]::new(
        $Context.Request.InputStream,
        $Context.Request.ContentEncoding
    )
    try {
        $body = $reader.ReadToEnd()
    }
    finally {
        $reader.Dispose()
    }
    if ([string]::IsNullOrWhiteSpace($body)) {
        throw [System.ArgumentException]::new("Request body cannot be empty.")
    }

    try {
        return ($body | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        throw [System.ArgumentException]::new("Request body is not valid JSON.")
    }
}

function Get-MountPreferenceResponse {
    $currentRcloneExe = Resolve-RcloneExecutable -ProjectRoot $PSScriptRoot -Settings $Settings
    if (-not $currentRcloneExe) {
        throw [System.InvalidOperationException]::new("Rclone executable is unavailable.")
    }
    $remotes = @(Get-ConfiguredRemotes -RcloneExecutable $currentRcloneExe)
    $startupScript = Join-Path $PSScriptRoot "Set-MissionControlStartup.ps1"
    if (-not (Test-Path -LiteralPath $startupScript -PathType Leaf)) {
        throw "Startup configuration script not found: $startupScript"
    }
    $startup = & $startupScript -Action Status -StartupDirectory $StartupDirectory
    return [ordered]@{
        ok = $true
        preferences = @(Get-MissionControlMountPreferences -ProjectRoot $PSScriptRoot -Remotes $remotes)
        startup = [ordered]@{
            enabled = [bool]$startup.Enabled
            launchesDesktop = [bool]($startup.Arguments -match '(?:^|\s)-LaunchDesktop(?:\s|$)')
            mountsDrives = [bool]($startup.Arguments -match '(?:^|\s)-MountDrives(?:\s|$)')
        }
    }
}

function Set-MountPreferenceFromRequest {
    param([Parameter(Mandatory)][object]$Payload)

    $remoteProperty = $Payload.PSObject.Properties["remoteName"]
    $driveProperty = $Payload.PSObject.Properties["drive"]
    $autoMountProperty = $Payload.PSObject.Properties["autoMount"]
    if (-not $remoteProperty -or $remoteProperty.Value -isnot [string] -or
        [string]::IsNullOrWhiteSpace($remoteProperty.Value) -or $remoteProperty.Value.Length -gt 200) {
        throw [System.ArgumentException]::new("remoteName must be a non-empty configured remote name.")
    }
    if (-not $driveProperty -or ($null -ne $driveProperty.Value -and $driveProperty.Value -isnot [string])) {
        throw [System.ArgumentException]::new("drive must be a drive-letter string or null.")
    }
    if (-not $autoMountProperty -or $autoMountProperty.Value -isnot [bool]) {
        throw [System.ArgumentException]::new("autoMount must be true or false.")
    }

    $currentRcloneExe = Resolve-RcloneExecutable -ProjectRoot $PSScriptRoot -Settings $Settings
    if (-not $currentRcloneExe) {
        throw [System.InvalidOperationException]::new("Rclone executable is unavailable.")
    }
    $remotes = @(Get-ConfiguredRemotes -RcloneExecutable $currentRcloneExe)
    $startupScript = Join-Path $PSScriptRoot "Set-MissionControlStartup.ps1"
    if (-not (Test-Path -LiteralPath $startupScript -PathType Leaf)) {
        throw "Startup configuration script not found: $startupScript"
    }

    # Verify shortcut ownership before changing preferences. An unrelated startup entry is never replaced.
    $null = & $startupScript -Action Status -StartupDirectory $StartupDirectory
    $mountsPath = Join-Path $PSScriptRoot "mounts.json"
    $hadMountsFile = Test-Path -LiteralPath $mountsPath -PathType Leaf
    $originalMounts = if ($hadMountsFile) {
        [System.IO.File]::ReadAllText($mountsPath, [System.Text.Encoding]::UTF8)
    }
    else { $null }

    try {
        $result = Set-MissionControlMountPreference -ProjectRoot $PSScriptRoot -Remotes $remotes `
            -RemoteName $remoteProperty.Value -Drive ([string]$driveProperty.Value) `
            -AutoMount ([bool]$autoMountProperty.Value)
        & $startupScript -Action Enable -LaunchDesktop -MountDrives:$result.AnyAutoMount `
            -StartupDirectory $StartupDirectory -Confirm:$false
    }
    catch {
        if ($hadMountsFile) {
            [System.IO.File]::WriteAllText(
                $mountsPath,
                $originalMounts,
                [System.Text.UTF8Encoding]::new($false)
            )
        }
        elseif (Test-Path -LiteralPath $mountsPath -PathType Leaf) {
            [System.IO.File]::Delete($mountsPath)
        }
        throw
    }

    $response = Get-MountPreferenceResponse
    $response["message"] = if ($result.Drive) {
        $autoMountState = if ($result.AutoMount) { "enabled" } else { "disabled" }
        "Saved $($result.Remote) on $($result.Drive). Sign-in AutoMount is $autoMountState for this remote."
    }
    else {
        "Saved $($result.Remote) as monitoring only."
    }
    return $response
}

function Set-MountPreferencesAndRestartFromRequest {
    param([Parameter(Mandatory)][object]$Payload)

    $mappingsProperty = $Payload.PSObject.Properties["mappings"]
    if (-not $mappingsProperty) {
        throw [System.ArgumentException]::new("mappings must contain one entry for every configured remote.")
    }
    $submittedMappings = @($mappingsProperty.Value)

    $currentRcloneExe = Resolve-RcloneExecutable -ProjectRoot $PSScriptRoot -Settings $Settings
    if (-not $currentRcloneExe) {
        throw [System.InvalidOperationException]::new("Rclone executable is unavailable.")
    }
    $remotes = @(Get-ConfiguredRemotes -RcloneExecutable $currentRcloneExe)
    $startupScript = Join-Path $PSScriptRoot "Set-MissionControlStartup.ps1"
    if (-not (Test-Path -LiteralPath $startupScript -PathType Leaf)) {
        throw "Startup configuration script not found: $startupScript"
    }

    # Capture both persisted preferences and owned Startup Apps state so a launch
    # failure can roll back without touching Rclone configuration or unrelated entries.
    $startupBefore = & $startupScript -Action Status -StartupDirectory $StartupDirectory
    $mountsPath = Join-Path $PSScriptRoot "mounts.json"
    $hadMountsFile = Test-Path -LiteralPath $mountsPath -PathType Leaf
    $originalMountsText = if ($hadMountsFile) {
        [System.IO.File]::ReadAllText($mountsPath, [System.Text.Encoding]::UTF8)
    }
    else { $null }
    $currentMounts = Get-ConfiguredMounts -ProjectRoot $PSScriptRoot -Remotes $remotes
    $previousMounts = @(
        foreach ($remote in $remotes) {
            if (-not $currentMounts.ContainsKey($remote.Name)) { continue }
            $mapping = $currentMounts[$remote.Name]
            [ordered]@{
                remote = $remote.Name
                drive = $mapping.Drive
                logFile = $mapping.LogFile
            }
        }
    )
    $recoveryStarted = $false

    try {
        $saved = Set-MissionControlMountPreferences -ProjectRoot $PSScriptRoot `
            -Remotes $remotes -Preferences $submittedMappings
        & $startupScript -Action Enable -LaunchDesktop -MountDrives:$saved.AnyAutoMount `
            -StartupDirectory $StartupDirectory -Confirm:$false
        $response = Get-MountPreferenceResponse

        if ($saved.MappedCount -gt 0 -or $previousMounts.Count -gt 0) {
            $recovery = Start-OperatorRecovery -Action "mount-restart" -PreviousMounts $previousMounts
            $recoveryStarted = $true
            $response["actionId"] = $recovery.actionId
            $response["message"] = "Saved $($saved.MappedCount) drive mapping(s). Mount restart started and will be verified."
        }
        else {
            $response["actionId"] = $null
            $response["message"] = "Saved monitoring-only preferences. No managed mounts needed restarting."
        }
        return $response
    }
    catch {
        if (-not $recoveryStarted) {
            if ($hadMountsFile) {
                [System.IO.File]::WriteAllText(
                    $mountsPath,
                    $originalMountsText,
                    [System.Text.UTF8Encoding]::new($false)
                )
            }
            elseif (Test-Path -LiteralPath $mountsPath -PathType Leaf) {
                [System.IO.File]::Delete($mountsPath)
            }
            try {
                $launchesDesktopBefore = [bool]($startupBefore.Arguments -match '(?:^|\s)-LaunchDesktop(?:\s|$)')
                $mountsDrivesBefore = [bool]($startupBefore.Arguments -match '(?:^|\s)-MountDrives(?:\s|$)')
                if ($startupBefore.Enabled) {
                    & $startupScript -Action Enable -LaunchDesktop:$launchesDesktopBefore `
                        -MountDrives:$mountsDrivesBefore -StartupDirectory $StartupDirectory -Confirm:$false
                }
                else {
                    & $startupScript -Action Disable -StartupDirectory $StartupDirectory -Confirm:$false
                }
            }
            catch {
                Write-Warning "Could not restore the previous owned Startup Apps state."
            }
        }
        throw
    }
}

$listener.Start()

Write-Host ""
Write-Host "Rclone Control Centre: http://localhost:$Port/"
Write-Host "Press Ctrl+C to stop the local API."
Write-Host ""

try {
    $HealthScheduleJob = Start-Job -Name "RcloneControlCentreHealthSchedule" `
        -ArgumentList $HealthScript, $HealthScheduleStartedAt.ToString("o") `
        -ScriptBlock {
            param($ScriptPath, $ScheduleStartedAt)

            # Background jobs use a child process that does not inherit the API's process policy.
            Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
            $nextRunAt = [DateTime]::Parse(
                $ScheduleStartedAt,
                [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind
            )
            while ($true) {
                $remainingSeconds = [Math]::Ceiling(($nextRunAt - (Get-Date)).TotalSeconds)
                if ($remainingSeconds -gt 0) {
                    Start-Sleep -Seconds $remainingSeconds
                }

                try {
                    & $ScriptPath -NoUi | Out-Null
                }
                catch {
                    Write-Warning "Scheduled Rclone health check failed: $($_.Exception.Message)"
                }

                $nextRunAt = $nextRunAt.AddMinutes(10)
                if ($nextRunAt -le (Get-Date)) {
                    $nextRunAt = (Get-Date).AddMinutes(10)
                }
            }
        }

    while ($listener.IsListening) {
        $context = $listener.GetContext()
        try {
            $remoteAddress = $context.Request.RemoteEndPoint.Address
            if ($remoteAddress.IsIPv4MappedToIPv6) {
                $remoteAddress = $remoteAddress.MapToIPv4()
            }
            if (-not [System.Net.IPAddress]::IsLoopback($remoteAddress)) {
                Send-Response -Context $context -StatusCode 403 `
                    -ContentType "application/json; charset=utf-8" `
                    -Body '{"ok":false,"message":"Only loopback clients are allowed."}'
                continue
            }

            $origin = $context.Request.Headers["Origin"]

        if ($origin) {
            try {
                $originUri = [Uri]$origin
                if (-not $originUri.IsLoopback) {
                    Send-Response -Context $context -StatusCode 403 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body '{"ok":false,"message":"Only local browser origins are allowed."}'
                    continue
                }

                $context.Response.Headers["Access-Control-Allow-Origin"] = $origin
                $context.Response.Headers["Vary"] = "Origin"
            }
            catch {
                Send-Response -Context $context -StatusCode 403 `
                    -ContentType "application/json; charset=utf-8" `
                    -Body '{"ok":false,"message":"Invalid request origin."}'
                continue
            }
        }

        if ($context.Request.HttpMethod -eq "OPTIONS") {
            $context.Response.Headers["Access-Control-Allow-Methods"] = "GET, POST, OPTIONS"
            $context.Response.Headers["Access-Control-Allow-Headers"] = "Content-Type"
            $context.Response.StatusCode = 204
            $context.Response.Close()
            continue
        }

        $path = $context.Request.Url.AbsolutePath.TrimEnd("/")
        if (-not $path) {
            $path = "/"
        }

        Write-Host "$($context.Request.HttpMethod) $path"

        if ($context.Request.HttpMethod -eq "GET" -and $path -eq "/") {
            if (-not (Test-Path -LiteralPath $DashboardFile -PathType Leaf)) {
                throw "Dashboard file not found: $DashboardFile"
            }

            $dashboardHtml = [System.IO.File]::ReadAllText($DashboardFile, [System.Text.Encoding]::UTF8)
            Send-Response -Context $context -StatusCode 200 `
                -ContentType "text/html; charset=utf-8" `
                -Body $dashboardHtml
            continue
        }

        if ($context.Request.HttpMethod -eq "GET" -and $path -eq "/favicon.svg") {
            if (-not (Test-Path -LiteralPath $FaviconFile -PathType Leaf)) {
                Send-Response -Context $context -StatusCode 404 `
                    -ContentType "application/json; charset=utf-8" `
                    -Body '{"ok":false,"message":"Favicon not found."}'
                continue
            }

            $faviconSvg = [System.IO.File]::ReadAllText($FaviconFile, [System.Text.Encoding]::UTF8)
            Send-Response -Context $context -StatusCode 200 `
                -ContentType "image/svg+xml; charset=utf-8" `
                -Body $faviconSvg
            continue
        }

        if ($context.Request.HttpMethod -eq "GET" -and $path -eq "/status") {
            $statusData = ConvertTo-OrderedMap -InputObject (Get-CurrentDashboardStatus)
            $statusData["nextAutomaticCheckAt"] = Get-NextAutomaticCheckAt

            Send-Response -Context $context -StatusCode 200 `
                -ContentType "application/json; charset=utf-8" `
                -Body ($statusData | ConvertTo-Json -Depth 20)
            continue
        }

        if ($context.Request.HttpMethod -eq "GET" -and $path -eq "/diagnostics") {
            $diagnostics = Get-CurrentDashboardStatus
            $context.Response.Headers["Content-Disposition"] = 'attachment; filename="rclone-diagnostics.json"'
            Send-Response -Context $context -StatusCode 200 `
                -ContentType "application/json; charset=utf-8" `
                -Body ($diagnostics | ConvertTo-Json -Depth 20)
            continue
        }

        if ($context.Request.HttpMethod -eq "GET" -and $path -eq "/mount-preferences") {
            try {
                $preferenceData = Get-MountPreferenceResponse
                Send-Response -Context $context -StatusCode 200 `
                    -ContentType "application/json; charset=utf-8" `
                    -Body ($preferenceData | ConvertTo-Json -Depth 12)
            }
            catch [System.InvalidOperationException] {
                Send-Response -Context $context -StatusCode 409 `
                    -ContentType "application/json; charset=utf-8" `
                    -Body (@{ ok = $false; message = (Protect-DiagnosticText $_.Exception.Message) } | ConvertTo-Json -Compress)
            }
            continue
        }

        if ($context.Request.HttpMethod -ne "POST") {
            $statusCode = if ($path -in @("/health", "/restart", "/oauth", "/reconnect", "/config", "/mount-preferences", "/mount-preferences/apply")) { 405 } else { 404 }
            Send-Response -Context $context -StatusCode $statusCode `
                -ContentType "application/json; charset=utf-8" `
                -Body '{"ok":false,"message":"Use POST for control actions."}'
            continue
        }

        switch ($path) {
            "/health" {
                if ($context.Request.HasEntityBody) {
                    Send-Response -Context $context -StatusCode 400 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body '{"ok":false,"message":"Health check requests do not accept a body."}'
                    continue
                }
                if (Test-RecoveryInProgress) {
                    Send-Response -Context $context -StatusCode 409 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body '{"ok":false,"message":"Health check is unavailable during an active recovery."}'
                    continue
                }
                if (-not (Test-Path -LiteralPath $HealthScript -PathType Leaf)) {
                    throw "Health check script not found: $HealthScript"
                }

                & $HealthScript -NoUi | Out-Null
                $result = @{ ok = $true; message = "Health check completed." } | ConvertTo-Json -Compress
                Send-Response -Context $context -StatusCode 200 `
                    -ContentType "application/json; charset=utf-8" -Body $result
            }
            "/restart" {
                if ($context.Request.HasEntityBody) {
                    Send-Response -Context $context -StatusCode 400 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body '{"ok":false,"message":"Mount restart requests do not accept a body."}'
                    continue
                }
                try {
                    $result = Start-OperatorRecovery -Action "mount-restart"
                    Send-Response -Context $context -StatusCode 202 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body ($result | ConvertTo-Json -Compress)
                }
                catch [System.InvalidOperationException] {
                    Send-Response -Context $context -StatusCode 409 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body (@{ ok = $false; message = (Protect-DiagnosticText $_.Exception.Message) } | ConvertTo-Json -Compress)
                }
            }
            "/oauth" {
                if ($context.Request.HasEntityBody) {
                    Send-Response -Context $context -StatusCode 400 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body '{"ok":false,"message":"OAuth Recovery Centre requests do not accept a body."}'
                    continue
                }
                if (-not (Test-Path -LiteralPath $OAuthRecoveryScript -PathType Leaf)) {
                    throw "OAuth recovery script not found: $OAuthRecoveryScript"
                }

                Start-Process -FilePath "wscript.exe" `
                    -ArgumentList ('"{0}"' -f $OAuthRecoveryScript) `
                    -WorkingDirectory $PSScriptRoot
                $result = @{ ok = $true; message = "OAuth recovery centre opened." } | ConvertTo-Json -Compress
                Send-Response -Context $context -StatusCode 202 `
                    -ContentType "application/json; charset=utf-8" -Body $result
            }
            "/reconnect" {
                try {
                    $payload = Read-JsonRequestBody -Context $context
                    $remoteNameProperty = $payload.PSObject.Properties["remoteName"]
                    if (-not $remoteNameProperty -or $remoteNameProperty.Value -isnot [string] -or
                        [string]::IsNullOrWhiteSpace($remoteNameProperty.Value) -or
                        $remoteNameProperty.Value.Length -gt 200) {
                        throw [System.ArgumentException]::new("remoteName must be a non-empty configured remote name.")
                    }

                    $result = Start-OperatorRecovery -Action "oauth-reconnect" `
                        -RemoteName $remoteNameProperty.Value
                    Send-Response -Context $context -StatusCode 202 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body ($result | ConvertTo-Json -Compress)
                }
                catch [System.ArgumentException] {
                    Send-Response -Context $context -StatusCode 400 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body (@{ ok = $false; message = (Protect-DiagnosticText $_.Exception.Message) } | ConvertTo-Json -Compress)
                }
                catch [System.InvalidOperationException] {
                    Send-Response -Context $context -StatusCode 409 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body (@{ ok = $false; message = (Protect-DiagnosticText $_.Exception.Message) } | ConvertTo-Json -Compress)
                }
            }
            "/config" {
                if ($context.Request.HasEntityBody) {
                    Send-Response -Context $context -StatusCode 400 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body '{"ok":false,"message":"Configuration requests do not accept a body."}'
                    continue
                }
                $currentRcloneExe = Resolve-RcloneExecutable -ProjectRoot $PSScriptRoot -Settings $Settings
                if (-not $currentRcloneExe) {
                    Send-Response -Context $context -StatusCode 409 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body '{"ok":false,"message":"Rclone executable is unavailable."}'
                    continue
                }

                Start-Process -FilePath $currentRcloneExe `
                    -ArgumentList "config" `
                    -WorkingDirectory $PSScriptRoot `
                    -WindowStyle Normal
                $result = @{ ok = $true; message = "Rclone configuration opened." } | ConvertTo-Json -Compress
                Send-Response -Context $context -StatusCode 202 `
                    -ContentType "application/json; charset=utf-8" -Body $result
            }
            "/mount-preferences" {
                try {
                    $payload = Read-JsonRequestBody -Context $context
                    $result = Set-MountPreferenceFromRequest -Payload $payload
                    Send-Response -Context $context -StatusCode 200 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body ($result | ConvertTo-Json -Depth 12)
                }
                catch [System.ArgumentException] {
                    Send-Response -Context $context -StatusCode 400 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body (@{ ok = $false; message = (Protect-DiagnosticText $_.Exception.Message) } | ConvertTo-Json -Compress)
                }
                catch [System.InvalidOperationException] {
                    Send-Response -Context $context -StatusCode 409 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body (@{ ok = $false; message = (Protect-DiagnosticText $_.Exception.Message) } | ConvertTo-Json -Compress)
                }
            }
            "/mount-preferences/apply" {
                try {
                    $payload = Read-JsonRequestBody -Context $context
                    $result = Set-MountPreferencesAndRestartFromRequest -Payload $payload
                    $statusCode = if ($result.actionId) { 202 } else { 200 }
                    Send-Response -Context $context -StatusCode $statusCode `
                        -ContentType "application/json; charset=utf-8" `
                        -Body ($result | ConvertTo-Json -Depth 12)
                }
                catch [System.ArgumentException] {
                    Send-Response -Context $context -StatusCode 400 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body (@{ ok = $false; message = (Protect-DiagnosticText $_.Exception.Message) } | ConvertTo-Json -Compress)
                }
                catch [System.InvalidOperationException] {
                    Send-Response -Context $context -StatusCode 409 `
                        -ContentType "application/json; charset=utf-8" `
                        -Body (@{ ok = $false; message = (Protect-DiagnosticText $_.Exception.Message) } | ConvertTo-Json -Compress)
                }
            }
            default {
                Send-Response -Context $context -StatusCode 404 `
                    -ContentType "application/json; charset=utf-8" `
                    -Body '{"ok":false,"message":"Unknown endpoint."}'
            }
        }
    }
    catch {
        $message = Protect-DiagnosticText -Text $_.Exception.Message
        Write-Host "API request failed: $message"

        if ($context.Response.OutputStream.CanWrite) {
            $body = @{ ok = $false; message = $message } | ConvertTo-Json -Compress
            try {
                Send-Response -Context $context -StatusCode 500 `
                    -ContentType "application/json; charset=utf-8" -Body $body
            }
            catch {
                Write-Warning "Could not send the API error response because the client connection had already closed."
            }
        }
    }
}
}
finally {
    if ($HealthScheduleJob) {
        if ($HealthScheduleJob.State -eq "Running") {
            Stop-Job -Job $HealthScheduleJob -ErrorAction SilentlyContinue
        }
        Remove-Job -Job $HealthScheduleJob -Force -ErrorAction SilentlyContinue
    }

    if ($listener.IsListening) {
        $listener.Stop()
    }
    $listener.Close()
}
