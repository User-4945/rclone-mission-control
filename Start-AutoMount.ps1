[CmdletBinding(SupportsShouldProcess)]
param([string]$ProjectRoot = $PSScriptRoot)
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
                Assert-WindowsDriveLetterAvailable -Drive $drive
                $process = Start-Process -FilePath $exe -ArgumentList ($arguments -join " ") -WorkingDirectory $ProjectRoot -WindowStyle Hidden -PassThru
                try {
                    $deadline = [DateTime]::UtcNow.AddSeconds(45)
                    while (-not $process.HasExited -and -not [IO.Directory]::Exists("$drive\") -and [DateTime]::UtcNow -lt $deadline) {
                        Start-Sleep -Milliseconds 500
                        $process.Refresh()
                    }
                    $state = if ($process.HasExited) {
                            "Rclone exited ($($process.ExitCode)): $(Get-MountLogDiagnostic -Path $log)"
                        }
                        elseif ([IO.Directory]::Exists("$drive\")) { "Drive available" } else { "Mount pending" }
                    if ($state -eq "Mount pending") {
                        $state = "Mount did not become ready in 45 seconds (process $($process.Id) is still running): $(Get-MountLogDiagnostic -Path $log)"
                        try {
                            Stop-Process -Id $process.Id -Force -ErrorAction Stop
                            [void]$process.WaitForExit(5000)
                        }
                        catch {
                            $state += " The timed-out process could not be stopped: $(Protect-DiagnosticText -Text $_.Exception.Message)"
                        }
                    }
                } finally { $process.Dispose() }
            }
        } catch { $state = Protect-DiagnosticText -Text $_.Exception.Message }
        [pscustomobject]@{remote=$remote.Name; drive=$drive; result=$state}
    }
    if (-not $WhatIfPreference) {
        Write-AtomicJsonFile -Path (Join-Path $ProjectRoot "automount-status.json") -Value @{
            checkedAt=(Get-Date).ToString("o"); results=@($results | Where-Object { $_ })
        }
    }
    $results
    $failures = @($results | Where-Object {
        $_ -and $_.result -notin @("Drive available", "Drive already in use")
    })
    if ($failures.Count -gt 0) {
        throw "Automatic mounting did not complete: $(($failures | ForEach-Object { "$($_.remote) [$($_.drive)]: $($_.result)" }) -join '; ')"
    }
} finally {
    if ($owned) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
