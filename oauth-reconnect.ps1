param(
    [string[]]$RemoteName,

    [switch]$AllRemotes,

    [Guid]$RecoveryId = [Guid]::Empty,

    [string]$ProjectRoot = $PSScriptRoot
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
$RecoveryStartedAt = (Get-Date).ToString("o")
$SelectedRemoteName = "All remotes"
$CompletedRemoteNames = [System.Collections.Generic.List[string]]::new()

function Set-RecoveryState {
    param(
        [Parameter(Mandatory)]
        [ValidateSet("started", "awaiting-sign-in", "verifying", "recovered", "failed")]
        [string]$State,

        [Parameter(Mandatory)]
        [string]$Message,

        [string]$VerifiedAt
    )

    Write-AtomicJsonFile -Path $RecoveryStateFile -Value ([ordered]@{
        actionId = $ActiveRecoveryId.ToString()
        action = "oauth-reconnect"
        remote = $SelectedRemoteName
        completedRemotes = @($CompletedRemoteNames)
        state = $State
        message = Protect-DiagnosticText -Text $Message
        startedAt = $RecoveryStartedAt
        updatedAt = (Get-Date).ToString("o")
        verifiedAt = $VerifiedAt
    })
}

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
    if ($AllRemotes) {
        $Targets = $RemoteDefinitions
    }
    else {
        if (-not $RemoteName -or $RemoteName.Count -eq 0) {
            throw "Select a configured remote before starting OAuth recovery."
        }
        $Targets = [System.Collections.Generic.List[object]]::new()
        foreach ($requestedName in $RemoteName) {
            $match = $RemoteDefinitions |
                Where-Object { [string]::Equals($_.Name, $requestedName, [System.StringComparison]::Ordinal) } |
                Select-Object -First 1
            if (-not $match) {
                throw "The requested remote is no longer in the discovered Rclone inventory."
            }
            $Targets.Add($match)
        }
        $Targets = $Targets.ToArray()
    }
    if ($Targets.Count -eq 0) {
        throw "No configured remotes are available for OAuth recovery."
    }

    $verifiedAt = $null
    foreach ($Remote in $Targets) {
        $SelectedRemoteName = $Remote.Name
        Set-RecoveryState -State "started" -Message "Starting Rclone reconnect for the selected remote."
        $remoteArgument = '"' + $Remote.Remote.Replace('"', '\"') + '"'
        $process = Start-Process -FilePath $RcloneExe `
            -ArgumentList "config reconnect $remoteArgument" `
            -WorkingDirectory $ProjectRoot `
            -WindowStyle Normal `
            -PassThru
        Set-RecoveryState -State "awaiting-sign-in" `
            -Message "Complete the Rclone sign-in flow, then close its window."
        $process.WaitForExit()

        if ($process.ExitCode -ne 0) {
            throw "Rclone reconnect exited with code $($process.ExitCode) for $($Remote.Name)."
        }

        Set-RecoveryState -State "verifying" -Message "Sign-in finished; confirming access with a fresh health check."
        & (Join-Path $ProjectRoot "check-rclone.ps1") `
            -NoUi -ProjectRoot $ProjectRoot -RecoveryId $ActiveRecoveryId
        $statusPath = Join-Path $ProjectRoot "status.json"
        if (-not (Test-Path -LiteralPath $statusPath -PathType Leaf)) {
            throw "The health check did not produce a status snapshot."
        }
        $freshStatus = Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        if (-not (Test-RemoteRecoveryOutcome -Status $freshStatus `
                -RemoteName $Remote.Name -ExpectedOutcome "Access")) {
            throw "A fresh health check did not confirm access to $($Remote.Name)."
        }

        $CompletedRemoteNames.Add($Remote.Name)
        $verifiedAt = $freshStatus.checkedAt
    }

    Set-RecoveryState -State "recovered" `
        -Message "Fresh health checks confirmed access to all selected remotes." `
        -VerifiedAt $verifiedAt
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
    if ($OwnsRecoveryMutex) {
        $RecoveryMutex.ReleaseMutex()
    }
    $RecoveryMutex.Dispose()
}
