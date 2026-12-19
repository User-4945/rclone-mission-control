[CmdletBinding()]
param()
$ErrorActionPreference = "Stop"
$root = Join-Path ([IO.Path]::GetTempPath()) ("MissionControl-AutoMount-" + [guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($root)
try {
    . (Join-Path (Split-Path $PSScriptRoot) "rclone-common.ps1")
    . (Join-Path (Split-Path $PSScriptRoot) "mount-preferences.ps1")
    $file = Join-Path $root "mounts.json"
    $remotes = @([pscustomobject]@{Name="Archive"},[pscustomobject]@{Name="München"})
    $legacy = @{remote="Archive";drive="Q:"}
    $new = @{remote="München";drive="R:";autoMount=$true}
    Write-AtomicJsonFile -Path $file -Value @{mounts=@($legacy,$new)}
    $first = Get-ConfiguredMounts -ProjectRoot $root -Remotes $remotes
    if ($first["Archive"].AutoMount -or -not $first["München"].AutoMount) {throw "Opt-in mismatch"}
    $new.drive="S:"
    $new.autoMount=$false
    Write-AtomicJsonFile -Path $file -Value @{mounts=@($legacy,$new)}
    $next = Get-ConfiguredMounts -ProjectRoot $root -Remotes $remotes
    if ($next["München"].Drive -ne "S:" -or $next["München"].AutoMount) {throw "Stale settings"}
    $new.autoMount="false"
    Write-AtomicJsonFile -Path $file -Value @{mounts=@($legacy,$new)}
    $rejected=$false
    try { $null=Get-ConfiguredMounts -ProjectRoot $root -Remotes $remotes } catch { $rejected=$_.Exception.Message -like "*autoMount must*" }
    if (-not $rejected) {throw "Invalid opt-in accepted"}
    Write-AtomicJsonFile -Path $file -Value ([ordered]@{
        schemaVersion = 1
        mounts = @(
            [ordered]@{remote="Archive";drive="Q:";custom="preserved"},
            [ordered]@{remote="München";drive="R:";autoMount=$false}
        )
    })
    $inventory = Get-WindowsDriveLetterInventory
    $available = @(67..90 | ForEach-Object { "$([char]$_):" } | Where-Object {
        -not $inventory.ContainsKey($_) -and $_ -notin @("Q:", "R:")
    })
    if ($available.Count -lt 1) { throw "No disposable drive letter is available for the preference test." }
    $saved = Set-MissionControlMountPreference -ProjectRoot $root -Remotes $remotes `
        -RemoteName "München" -Drive $available[0] -AutoMount $true
    if ($saved.Drive -ne $available[0] -or -not $saved.AutoMount -or -not $saved.AnyAutoMount) {
        throw "The preference editor did not return the saved Unicode mapping."
    }
    $document = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($document.schemaVersion -ne 1 -or
        @($document.mounts | Where-Object remote -eq "Archive")[0].custom -ne "preserved") {
        throw "The preference editor did not preserve unrelated fields."
    }
    $state = @(Get-MissionControlMountPreferences -ProjectRoot $root -Remotes $remotes |
        Where-Object remote -eq "München")
    if ($state.Count -ne 1 -or $state[0].drive -ne $available[0] -or -not $state[0].autoMount) {
        throw "The preference reader did not return the saved mapping."
    }
    $removed = Set-MissionControlMountPreference -ProjectRoot $root -Remotes $remotes `
        -RemoteName "München" -Drive "" -AutoMount $false
    if ($removed.Drive -or $removed.AutoMount) { throw "Monitoring-only mode was not saved." }
    if (@((Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json).mounts |
        Where-Object remote -eq "München").Count -ne 0) {
        throw "Monitoring-only mode should remove the drive mapping."
    }
    "PASS: legacy opt-out, explicit opt-in, Unicode, safe editing, field preservation, monitoring-only removal and invalid boolean."
} finally {
    if (Test-Path -LiteralPath $file) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($root)
}
