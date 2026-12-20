[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$RcloneExecutable
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$projectRoot = Split-Path -Parent $PSScriptRoot
$fixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) `
    ("Rclone Mission Control AutoMount " + [Guid]::NewGuid().ToString("N"))
$installRoot = Join-Path $fixtureRoot "Rclone install"
$configPath = Join-Path $fixtureRoot "rclone.conf"
$remoteData = Join-Path $fixtureRoot "remote data"
$fixtureRclone = Join-Path $installRoot "rclone.exe"
$previousConfig = $env:RCLONE_CONFIG
$fixtureProcessIds = @()
$drive = $null

function Assert-True {
    param([Parameter(Mandatory)][object]$Condition, [Parameter(Mandatory)][string]$Message)
    if (-not [bool]$Condition) { throw $Message }
}

function Get-FixtureMountProcesses {
    @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -ieq "rclone.exe" -and [string]$_.CommandLine -and
        ([string]$_.CommandLine).IndexOf($fixtureRclone, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and
        ([string]$_.CommandLine) -match '(?i)(?:^|\s)mount\s+'
    })
}

try {
    New-Item -Path $installRoot -ItemType Directory -Force | Out-Null
    New-Item -Path $remoteData -ItemType Directory -Force | Out-Null
    Copy-Item -LiteralPath $RcloneExecutable -Destination $fixtureRclone
    [System.IO.File]::WriteAllText((Join-Path $remoteData "fixture.txt"), "AutoMount fixture",
        [System.Text.UTF8Encoding]::new($false))
    [System.IO.File]::WriteAllText($configPath, "", [System.Text.UTF8Encoding]::new($false))
    $env:RCLONE_CONFIG = $configPath

    & (Join-Path $projectRoot "Install-MissionControl.ps1") `
        -RcloneInstallPath $installRoot -SourcePath $projectRoot -Force
    . (Join-Path $installRoot "rclone-common.ps1")
    Assert-True (Test-WinFspInstalled) "WinFsp is required for the disposable AutoMount validation."

    $inventory = Get-WindowsDriveLetterInventory
    $drive = @(90..81 | ForEach-Object { "$([char]$_):" } |
        Where-Object { -not $inventory.ContainsKey($_) } | Select-Object -First 1)
    Assert-True ($drive.Count -eq 1) "No free disposable drive letter was available between Q: and Z:."
    $drive = $drive[0]

    $createOutput = @(& $fixtureRclone --config $configPath config create `
        "Fixture AutoMount" alias "remote=$remoteData" 2>&1)
    Assert-True ($LASTEXITCODE -eq 0) `
        "Could not create the local fixture remote: $($createOutput -join ' ')"
    [System.IO.File]::WriteAllText(
        (Join-Path $installRoot "mounts.json"),
        (@{ mounts = @(@{ remote = "Fixture AutoMount"; drive = $drive }) } |
            ConvertTo-Json -Depth 5),
        [System.Text.UTF8Encoding]::new($false)
    )

    $launcher = Join-Path $installRoot "run-clouds-hidden.vbs"
    $launch = Start-Process -FilePath "$env:SystemRoot\System32\wscript.exe" `
        -ArgumentList @("`"$launcher`"") -WorkingDirectory $installRoot -PassThru
    Assert-True ($launch.WaitForExit(10000)) "The hidden AutoMount launcher did not return within 10 seconds."
    Assert-True ($launch.ExitCode -eq 0) "The hidden AutoMount launcher returned exit code $($launch.ExitCode)."

    $recovery = $null
    for ($attempt = 0; $attempt -lt 120; $attempt++) {
        Start-Sleep -Milliseconds 500
        $fixtureProcessIds = @(Get-FixtureMountProcesses | ForEach-Object { [int]$_.ProcessId })
        $statePath = Join-Path $installRoot "recovery-state.json"
        if (Test-Path -LiteralPath $statePath -PathType Leaf) {
            try {
                $recovery = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 |
                    ConvertFrom-Json -ErrorAction Stop
            } catch { $recovery = $null }
        }
        if ($recovery -and $recovery.state -in @("recovered", "failed")) { break }
    }
    Assert-True ($recovery -and $recovery.state -eq "recovered") `
        "AutoMount did not reach a recovered state: $($recovery | ConvertTo-Json -Compress)"
    Assert-True ($fixtureProcessIds.Count -eq 1) `
        "Expected exactly one fixture Rclone mount process; found $($fixtureProcessIds.Count)."
    Assert-True (Test-Path -LiteralPath (Join-Path $drive "fixture.txt") -PathType Leaf) `
        "The disposable mounted drive did not expose the fixture file."
    $status = Get-Content -LiteralPath (Join-Path $installRoot "status.json") -Raw -Encoding UTF8 |
        ConvertFrom-Json -ErrorAction Stop
    $remoteStatus = @($status.remotes | Where-Object { $_.name -ceq "Fixture AutoMount" })
    Assert-True ($remoteStatus.Count -eq 1 -and $remoteStatus[0].mounted -eq $true -and
        $remoteStatus[0].mountStatus -eq "available") `
        "The post-mount health check did not confirm the disposable drive."

    Write-Output "PASS: hidden AutoMount launcher mounted and verified a disposable local remote on $drive"
}
finally {
    foreach ($process in @(Get-FixtureMountProcesses)) {
        Stop-Process -Id ([int]$process.ProcessId) -Force -ErrorAction SilentlyContinue
    }
    if ($drive) {
        for ($attempt = 0; $attempt -lt 40 -and (Test-Path -LiteralPath $drive); $attempt++) {
            Start-Sleep -Milliseconds 250
        }
    }
    if ($previousConfig) { $env:RCLONE_CONFIG = $previousConfig }
    else { Remove-Item Env:RCLONE_CONFIG -ErrorAction SilentlyContinue }
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        if (-not (Test-Path -LiteralPath $fixtureRoot)) { break }
        try {
            Remove-Item -LiteralPath $fixtureRoot -Recurse -Force -ErrorAction Stop
            break
        }
        catch {
            if ($attempt -eq 19) { throw }
            Start-Sleep -Milliseconds 250
        }
    }
}
