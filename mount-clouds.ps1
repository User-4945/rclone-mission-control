param(
    [Guid]$RecoveryId = [Guid]::Empty,

    [string]$ProjectRoot = $PSScriptRoot,

    [string]$PreviousMountPlanPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
$CommonScript = Join-Path $ProjectRoot "rclone-common.ps1"
if (-not (Test-Path -LiteralPath $CommonScript -PathType Leaf)) {
    throw "Rclone helper module not found: $CommonScript"
}
. $CommonScript

$RecoveryStateFile = Join-Path $ProjectRoot "recovery-state.json"
$RecoveryMutex = [System.Threading.Mutex]::new($false, "Local\RcloneMissionControlRecovery")
$OwnsRecoveryMutex = $false
$ActiveRecoveryId = if ($RecoveryId -eq [Guid]::Empty) { [Guid]::NewGuid() } else { $RecoveryId }
$ResolvedPreviousMountPlanPath = $null

function Set-RecoveryState {
    param(
        [Parameter(Mandatory)]
        [ValidateSet("started", "verifying", "recovered", "failed")]
        [string]$State,

        [Parameter(Mandatory)]
        [string]$Message,

        [string]$VerifiedAt
    )

    $value = [ordered]@{
        actionId = $ActiveRecoveryId.ToString()
        action = "mount-restart"
        state = $State
        message = Protect-DiagnosticText -Text $Message
        startedAt = $RecoveryStartedAt
        updatedAt = (Get-Date).ToString("o")
        verifiedAt = $VerifiedAt
    }
    Write-AtomicJsonFile -Path $RecoveryStateFile -Value $value
}

$RecoveryStartedAt = (Get-Date).ToString("o")

try {
    $OwnsRecoveryMutex = $RecoveryMutex.WaitOne(0)
    if (-not $OwnsRecoveryMutex) {
        throw "Another recovery action is already running."
    }

    $currentState = if (Test-Path -LiteralPath $RecoveryStateFile -PathType Leaf) {
        Get-Content -LiteralPath $RecoveryStateFile -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    }
    else {
        $null
    }
    if ($currentState -and $currentState.state -in @("started", "awaiting-sign-in", "verifying") -and
        $currentState.actionId -ne $ActiveRecoveryId.ToString()) {
        throw "Another recovery action is already active."
    }

    $Settings = Get-ControlCenterSettings -ProjectRoot $ProjectRoot
    $RcloneExe = Resolve-RcloneExecutable -ProjectRoot $ProjectRoot -Settings $Settings
    if (-not $RcloneExe) {
        throw "Rclone executable was not found. Add Rclone to PATH or configure rcloneExecutable."
    }

    $RemoteDefinitions = @(Get-ConfiguredRemotes -RcloneExecutable $RcloneExe)
    $MountsByRemote = Get-ConfiguredMounts -ProjectRoot $ProjectRoot -Remotes $RemoteDefinitions
    $PreviousMounts = [System.Collections.Generic.List[object]]::new()
    if (-not [string]::IsNullOrWhiteSpace($PreviousMountPlanPath)) {
        $ResolvedPreviousMountPlanPath = [System.IO.Path]::GetFullPath($PreviousMountPlanPath)
        $expectedPlanDirectory = [System.IO.Path]::GetFullPath($ProjectRoot).TrimEnd("\")
        if ([System.IO.Path]::GetDirectoryName($ResolvedPreviousMountPlanPath).TrimEnd("\") -cne $expectedPlanDirectory -or
            [System.IO.Path]::GetFileName($ResolvedPreviousMountPlanPath) -notmatch '^recovery-mount-plan-[0-9a-f-]{36}\.json$' -or
            -not (Test-Path -LiteralPath $ResolvedPreviousMountPlanPath -PathType Leaf)) {
            throw "The previous mount plan path is invalid."
        }
        $plan = Get-Content -LiteralPath $ResolvedPreviousMountPlanPath -Raw -Encoding UTF8 |
            ConvertFrom-Json -ErrorAction Stop
        $planMounts = Get-ObjectPropertyValue -InputObject $plan -Name "mounts" -DefaultValue @()
        foreach ($mapping in @($planMounts)) {
            $remoteName = [string](Get-ObjectPropertyValue -InputObject $mapping -Name "remote")
            $drive = [string](Get-ObjectPropertyValue -InputObject $mapping -Name "drive")
            $logFile = [string](Get-ObjectPropertyValue -InputObject $mapping -Name "logFile")
            if ([string]::IsNullOrWhiteSpace($remoteName) -or $drive -notmatch '^[A-Za-z]:?$' -or
                ($logFile -and [System.IO.Path]::GetFileName($logFile) -ne $logFile)) {
                throw "The previous mount plan contains an invalid entry."
            }
            $PreviousMounts.Add([pscustomobject]@{
                Remote = $remoteName
                Drive = $drive.TrimEnd(":").ToUpperInvariant() + ":"
                LogFile = $logFile
            })
        }
    }
    if ($MountsByRemote.Count -eq 0 -and $PreviousMounts.Count -eq 0) {
        throw "No remotes have drive mappings. Add mappings to mounts.json before restarting mounts."
    }
    Assert-WinFspInstalled

    $LogDirectory = Resolve-ControlCenterPath -Path $Settings.logDirectory -ProjectRoot $ProjectRoot
    if (-not (Test-Path -LiteralPath $LogDirectory -PathType Container)) {
        New-Item -Path $LogDirectory -ItemType Directory -Force | Out-Null
    }

    Set-RecoveryState -State "started" -Message "Restarting configured managed mounts."
    # Match the command emitted by this installation, including the remote, drive and
    # log path. A matching drive letter alone cannot establish mount ownership.
    $managedCommands = [System.Collections.Generic.List[string]]::new()
    foreach ($definition in $RemoteDefinitions) {
        if (-not $MountsByRemote.ContainsKey($definition.Name)) { continue }
        $mapping = $MountsByRemote[$definition.Name]
        $logName = Get-RcloneLogFileName -RemoteName $definition.Name -ConfiguredFileName $mapping.LogFile
        $logPath = Join-Path $LogDirectory $logName
        $remoteArgument = [regex]::Escape(('"{0}"' -f $definition.Remote.Replace('"', '\"')))
        $driveArgument = [regex]::Escape($mapping.Drive)
        $logArgument = [regex]::Escape(('"{0}"' -f $logPath))
        $managedCommands.Add("^\s*(?:`"[^`"]+`"|\S+)\s+mount\s+$remoteArgument\s+$driveArgument\s+.*--log-file\s+$logArgument\s+--log-level\s+INFO\s*$")
    }
    foreach ($previous in $PreviousMounts) {
        $definition = $RemoteDefinitions | Where-Object {
            [string]::Equals($_.Name, $previous.Remote, [StringComparison]::Ordinal)
        } | Select-Object -First 1
        if (-not $definition) { continue }
        $logName = Get-RcloneLogFileName -RemoteName $definition.Name -ConfiguredFileName $previous.LogFile
        $logPath = Join-Path $LogDirectory $logName
        $remoteArgument = [regex]::Escape(('"{0}"' -f $definition.Remote.Replace('"', '\"')))
        $driveArgument = [regex]::Escape($previous.Drive)
        $logArgument = [regex]::Escape(('"{0}"' -f $logPath))
        $pattern = "^\s*(?:`"[^`"]+`"|\S+)\s+mount\s+$remoteArgument\s+$driveArgument\s+.*--log-file\s+$logArgument\s+--log-level\s+INFO\s*$"
        if (-not $managedCommands.Contains($pattern)) { $managedCommands.Add($pattern) }
    }
    $ManagedMountProcesses = @(foreach ($candidate in Get-CimInstance Win32_Process -Filter "Name = 'rclone.exe'") {
        if ($candidate.ExecutablePath -ine $RcloneExe) { continue }
        foreach ($pattern in $managedCommands) {
            if ($candidate.CommandLine -cmatch $pattern) { $candidate; break }
        }
    })

    $initialDriveInventory = Get-WindowsDriveLetterInventory
    foreach ($mountConfiguration in $MountsByRemote.Values) {
        $drive = $mountConfiguration.Drive.ToUpperInvariant()
        if (-not $initialDriveInventory.ContainsKey($drive)) {
            continue
        }

        $drivePattern = '(?i)(?:^|\s)"?{0}"?(?:\s|$)' -f
            [System.Text.RegularExpressions.Regex]::Escape($drive)
        $ownedProcess = @($ManagedMountProcesses | Where-Object { $_.CommandLine -match $drivePattern })
        if ($ownedProcess.Count -eq 0) {
            throw "Drive $drive is occupied by $($initialDriveInventory[$drive]); no mount was stopped or started."
        }
    }

    foreach ($process in $ManagedMountProcesses) {
        Stop-Process -Id $process.ProcessId -Force -ErrorAction Stop
    }

    $mountDrives = @($MountsByRemote.Values | ForEach-Object { $_.Drive.ToUpperInvariant() } | Sort-Object -Unique)
    $cleanupDrives = @(
        @($mountDrives) + @($PreviousMounts | ForEach-Object { $_.Drive.ToUpperInvariant() }) |
            Sort-Object -Unique
    )
    $unavailableDrives = @()
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        $driveInventory = Get-WindowsDriveLetterInventory
        $unavailableDrives = @($cleanupDrives | Where-Object { $driveInventory.ContainsKey($_) })
        if ($unavailableDrives.Count -eq 0) {
            break
        }
        Start-Sleep -Milliseconds 500
    }
    if ($unavailableDrives.Count -gt 0) {
        throw "Managed mount drive(s) did not become available after stopping their Rclone processes: $($unavailableDrives -join ', ')."
    }

    $MountOptions = @($Settings.mountOptions | ForEach-Object { [string]$_ })
    foreach ($RemoteInfo in $RemoteDefinitions) {
        if (-not $MountsByRemote.ContainsKey($RemoteInfo.Name)) {
            continue
        }

        $MountConfiguration = $MountsByRemote[$RemoteInfo.Name]
        Assert-WindowsDriveLetterAvailable -Drive $MountConfiguration.Drive
        $LogFileName = Get-RcloneLogFileName `
            -RemoteName $RemoteInfo.Name `
            -ConfiguredFileName $MountConfiguration.LogFile
        $LogPath = Join-Path $LogDirectory $LogFileName
        $Arguments = @(
            "mount"
            ('"{0}"' -f $RemoteInfo.Remote.Replace('"', '\"'))
            $MountConfiguration.Drive
            $MountOptions
            "--log-file"
            ('"{0}"' -f $LogPath.Replace('"', '\"'))
            "--log-level"
            "INFO"
        )
        Start-Process -FilePath $RcloneExe `
            -ArgumentList ($Arguments -join " ") `
            -WorkingDirectory $ProjectRoot `
            -WindowStyle Hidden | Out-Null
    }

    Set-RecoveryState -State "verifying" -Message "Mounts restarted; running a fresh health check."
    $pendingMountDrives = @($mountDrives)
    for ($attempt = 0; $attempt -lt 120 -and $pendingMountDrives.Count -gt 0; $attempt++) {
        Start-Sleep -Milliseconds 500
        $pendingMountDrives = @($mountDrives | Where-Object {
            -not (Test-Path -LiteralPath ("{0}\" -f $_))
        })
    }
    if ($pendingMountDrives.Count -gt 0) {
        throw "Managed mount drive(s) did not become available after startup: $($pendingMountDrives -join ', ')."
    }
    & (Join-Path $ProjectRoot "check-rclone.ps1") `
        -NoUi -ProjectRoot $ProjectRoot -RecoveryId $ActiveRecoveryId

    $statusPath = Join-Path $ProjectRoot "status.json"
    if (-not (Test-Path -LiteralPath $statusPath -PathType Leaf)) {
        throw "The health check did not produce a status snapshot."
    }
    $freshStatus = Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    $expectedRemotes = @($RemoteDefinitions | Where-Object { $MountsByRemote.ContainsKey($_.Name) })
    $verificationFailures = [System.Collections.Generic.List[string]]::new()
    foreach ($remote in $expectedRemotes) {
        if (-not (Test-RemoteRecoveryOutcome -Status $freshStatus `
                -RemoteName $remote.Name -ExpectedOutcome "Mount")) {
            $verificationFailures.Add($remote.Name)
        }
    }

    if ($verificationFailures.Count -gt 0) {
        throw "Mount verification failed for $($verificationFailures -join ', ')."
    }

    $successMessage = if ($expectedRemotes.Count -eq 0) {
        "Managed mounts stopped; no drive mappings remain."
    }
    else {
        "All configured managed mounts passed the fresh health check."
    }
    Set-RecoveryState -State "recovered" `
        -Message $successMessage `
        -VerifiedAt $freshStatus.checkedAt
}
catch {
    $failureMessage = Protect-DiagnosticText -Text $_.Exception.Message
    if ($OwnsRecoveryMutex) {
        try {
            Set-RecoveryState -State "failed" -Message $failureMessage
        }
        catch {
            Write-Warning "Could not persist recovery failure state."
        }
    }
    throw $failureMessage
}
finally {
    if ($ResolvedPreviousMountPlanPath -and
        (Test-Path -LiteralPath $ResolvedPreviousMountPlanPath -PathType Leaf)) {
        Remove-Item -LiteralPath $ResolvedPreviousMountPlanPath -Force -ErrorAction SilentlyContinue
    }
    if ($OwnsRecoveryMutex) {
        $RecoveryMutex.ReleaseMutex()
    }
    $RecoveryMutex.Dispose()
}
