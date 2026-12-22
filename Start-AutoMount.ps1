[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ProjectRoot = $PSScriptRoot,

    [ValidateRange(1, 5)]
    [int]$MaximumAttempts = 3,

    [ValidateRange(0, 120)]
    [int]$InitialRetryDelaySeconds = 5
)
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
. (Join-Path $ProjectRoot "rclone-common.ps1")
$settings = Get-ControlCenterSettings -ProjectRoot $ProjectRoot
$exe = Resolve-RcloneExecutable -ProjectRoot $ProjectRoot -Settings $settings
if (-not $exe) { throw "Configured Rclone executable unavailable." }

function Get-MountLogDiagnostic {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return "No Rclone log was created."
    }
    $tail = @(Get-Content -LiteralPath $Path -Encoding UTF8 -Tail 12 -ErrorAction SilentlyContinue) |
        ForEach-Object { Protect-DiagnosticText -Text ([string]$_) } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    if ($tail.Count -eq 0) { return "The Rclone log is empty." }
    return ($tail -join " | ")
}

function Get-MountLogRetrySignal {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return "No Rclone log was created."
    }
    $line = @(Get-Content -LiteralPath $Path -Encoding UTF8 -Tail 12 -ErrorAction SilentlyContinue) |
        ForEach-Object { Protect-DiagnosticText -Text ([string]$_) } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -Last 1
    if (-not $line) { return "The Rclone log is empty." }
    return [string]$line
}

$mutex = [Threading.Mutex]::new($false,"Local\RcloneMissionControlRecovery")
$owned = $false
try {
    try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { throw "Another mount or recovery operation is running." }
    $remotes = @(Get-ConfiguredRemotes -RcloneExecutable $exe)
    $map = Get-ConfiguredMounts -ProjectRoot $ProjectRoot -Remotes $remotes
    $results = foreach ($remote in $remotes) {
        if (-not $map.ContainsKey($remote.Name)) { continue }
        $mapping = $map[$remote.Name]
        if (-not $mapping.AutoMount) { continue }
        $drive = $mapping.Drive
        $state = "Skipped"
        $attemptCount = 0
        try {
            $occupied = Get-WindowsDriveLetterInventory
            $pattern = '(?i)(?:^|\s)"?' + [regex]::Escape($drive) + '"?(?:\s|$)'
            $pending = @(Get-CimInstance Win32_Process -Filter "Name='rclone.exe'" -ErrorAction Stop |
                Where-Object { $_.CommandLine -match '(?i)\bmount\s' -and $_.CommandLine -match $pattern })
            if ($occupied.ContainsKey($drive) -or $pending.Count) { $state = "Drive already in use" }
            elseif ($PSCmdlet.ShouldProcess("$($remote.Name) on $drive","Start missing mount")) {
                Assert-WinFspInstalled
                $logs = Resolve-ControlCenterPath -ProjectRoot $ProjectRoot -Path $settings.logDirectory
                [void][IO.Directory]::CreateDirectory($logs)
                $log = Join-Path $logs (Get-RcloneLogFileName -RemoteName $remote.Name -ConfiguredFileName $mapping.LogFile)
                $configArguments = @()
                if (-not [string]::IsNullOrWhiteSpace($env:RCLONE_CONFIG)) {
                    $configPath = [IO.Path]::GetFullPath($env:RCLONE_CONFIG)
                    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
                        throw "RCLONE_CONFIG does not point to a readable file."
                    }
                    $configArguments = @("--config", ('"{0}"' -f $configPath.Replace('"','\"')))
                }
                $arguments = $configArguments + @("mount", ('"{0}"' -f $remote.Remote.Replace('"','\"')), $drive) +
                    @($settings.mountOptions) + @("--log-file", ('"{0}"' -f $log), "--log-level", "INFO")
                $retry = Invoke-RcloneTransientRetry -MaximumAttempts $MaximumAttempts `
                    -InitialDelaySeconds $InitialRetryDelaySeconds -Operation {
                    param($attempt)

                    $currentInventory = Get-WindowsDriveLetterInventory
                    $currentPending = @(Get-CimInstance Win32_Process -Filter "Name='rclone.exe'" -ErrorAction Stop |
                        Where-Object { $_.CommandLine -match '(?i)\bmount\s' -and $_.CommandLine -match $pattern })
                    if ($currentInventory.ContainsKey($drive) -or $currentPending.Count) {
                        return [pscustomobject]@{
                            Succeeded = $true
                            Diagnostic = ""
                            State = "Drive already in use"
                        }
                    }

                    Assert-WindowsDriveLetterAvailable -Drive $drive
                    $process = Start-Process -FilePath $exe -ArgumentList ($arguments -join " ") `
                        -WorkingDirectory $ProjectRoot -WindowStyle Hidden -PassThru
                    try {
                        $deadline = [DateTime]::UtcNow.AddSeconds(45)
                        while (-not $process.HasExited -and -not [IO.Directory]::Exists("$drive\") -and [DateTime]::UtcNow -lt $deadline) {
                            Start-Sleep -Milliseconds 500
                            $process.Refresh()
                        }
                        if ([IO.Directory]::Exists("$drive\")) {
                            return [pscustomobject]@{
                                Succeeded = $true
                                Diagnostic = ""
                                State = "Drive available"
                            }
                        }
                        if ($process.HasExited) {
                            return [pscustomobject]@{
                                Succeeded = $false
                                Diagnostic = Get-MountLogRetrySignal -Path $log
                                State = "Rclone exited ($($process.ExitCode)): $(Get-MountLogDiagnostic -Path $log)"
                            }
                        }

                        $timeoutState = "Mount did not become ready in 45 seconds (process $($process.Id) is still running): $(Get-MountLogDiagnostic -Path $log)"
                        try {
                            Stop-Process -Id $process.Id -Force -ErrorAction Stop
                            [void]$process.WaitForExit(5000)
                        }
                        catch {
                            $timeoutState += " The timed-out process could not be stopped: $(Protect-DiagnosticText -Text $_.Exception.Message)"
                        }
                        return [pscustomobject]@{
                            Succeeded = $false
                            Diagnostic = "Mount readiness timeout"
                            State = $timeoutState
                        }
                    }
                    finally {
                        $process.Dispose()
                    }
                }
                $attemptCount = $retry.Attempts
                $state = [string](Get-ObjectPropertyValue -InputObject $retry.Outcome -Name "State" -DefaultValue "Mount failed.")
                if ($state -eq "Drive available" -and $attemptCount -gt 1) {
                    $state = "Drive available after $attemptCount attempts"
                }
            }
        } catch { $state = Protect-DiagnosticText -Text $_.Exception.Message }
        [pscustomobject]@{remote=$remote.Name; drive=$drive; result=$state; attempts=$attemptCount}
    }
    if (-not $WhatIfPreference) {
        Write-AtomicJsonFile -Path (Join-Path $ProjectRoot "automount-status.json") -Value @{
            checkedAt=(Get-Date).ToString("o"); results=@($results | Where-Object { $_ })
        }
    }
    $results
    $failures = @($results | Where-Object {
        $_ -and $_.result -notlike "Drive available*" -and $_.result -ne "Drive already in use" -and
            -not ($WhatIfPreference -and $_.result -eq "Skipped")
    })
    if ($failures.Count -gt 0) {
        throw "Automatic mounting did not complete: $(($failures | ForEach-Object { "$($_.remote) [$($_.drive)]: $($_.result)" }) -join '; ')"
    }
} finally {
    if ($owned) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
