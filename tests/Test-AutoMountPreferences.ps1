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

    $remotes = @(
        [pscustomobject]@{Name="Archive"},
        [pscustomobject]@{Name="München"},
        [pscustomobject]@{Name="New Remote"}
    )
    Write-AtomicJsonFile -Path $file -Value ([ordered]@{
        schemaVersion = 1
        documentNote = "preserved"
        mounts = @(
            [ordered]@{remote="Archive";drive="Q:";autoMount=$false;custom="preserved"},
            [ordered]@{remote="München";drive="R:";autoMount=$true},
            [ordered]@{remote="Temporarily Missing";drive="T:";autoMount=$false;custom="keep absent"}
        )
    })
    $batchInventory = Get-WindowsDriveLetterInventory
    $batchDrives = @(67..90 | ForEach-Object { "$([char]$_):" } | Where-Object {
        -not $batchInventory.ContainsKey($_) -and $_ -notin @("Q:", "R:", "T:")
    })
    if ($batchDrives.Count -lt 2) { throw "Two disposable drive letters are required for the batch preference test." }
    $batchResult = Set-MissionControlMountPreferences -ProjectRoot $root -Remotes $remotes -Preferences @(
        [pscustomobject]@{remoteName="Archive";drive=$batchDrives[0];autoMount=$true},
        [pscustomobject]@{remoteName="München";drive=$null;autoMount=$false},
        [pscustomobject]@{remoteName="New Remote";drive=$batchDrives[1];autoMount=$false}
    )
    if ($batchResult.MappedCount -ne 2 -or -not $batchResult.AnyAutoMount) {
        throw "The batch editor returned an incorrect mapping summary."
    }
    $batchDocument = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
    $archive = @($batchDocument.mounts | Where-Object remote -ceq "Archive")
    $newRemote = @($batchDocument.mounts | Where-Object remote -ceq "New Remote")
    $absent = @($batchDocument.mounts | Where-Object remote -ceq "Temporarily Missing")
    if ($batchDocument.documentNote -ne "preserved" -or $archive.Count -ne 1 -or
        $archive[0].drive -ne $batchDrives[0] -or $archive[0].custom -ne "preserved" -or
        $newRemote.Count -ne 1 -or $newRemote[0].drive -ne $batchDrives[1] -or
        $absent.Count -ne 1 -or $absent[0].custom -ne "keep absent") {
        throw "The batch editor did not add the new remote while preserving document and absent-remote fields."
    }
    $beforeRejectedBatch = Get-Content -LiteralPath $file -Raw -Encoding UTF8
    $duplicateRejected = $false
    try {
        $null = Set-MissionControlMountPreferences -ProjectRoot $root -Remotes $remotes -Preferences @(
            [pscustomobject]@{remoteName="Archive";drive=$batchDrives[0];autoMount=$false},
            [pscustomobject]@{remoteName="München";drive=$batchDrives[0];autoMount=$false},
            [pscustomobject]@{remoteName="New Remote";drive=$null;autoMount=$false}
        )
    } catch { $duplicateRejected = $_.Exception.Message -like "*assigned more than once*" }
    if (-not $duplicateRejected -or (Get-Content -LiteralPath $file -Raw -Encoding UTF8) -cne $beforeRejectedBatch) {
        throw "A duplicate batch drive assignment was not rejected atomically."
    }
    $incompleteRejected = $false
    try {
        $null = Set-MissionControlMountPreferences -ProjectRoot $root -Remotes $remotes -Preferences @(
            [pscustomobject]@{remoteName="Archive";drive=$null;autoMount=$false}
        )
    } catch { $incompleteRejected = $_.Exception.Message -like "*every remote*" }
    if (-not $incompleteRejected) { throw "An incomplete current-inventory batch was accepted." }

    foreach ($transientMessage in @(
        'dial tcp: lookup example.invalid: no such host',
        'temporary failure in name resolution',
        'connection timed out',
        'TLS handshake timeout'
    )) {
        if (-not (Test-RcloneTransientNetworkFailure -Text $transientMessage)) {
            throw "A transient network failure was not classified for retry: $transientMessage"
        }
    }
    foreach ($permanentMessage in @(
        'invalid_grant: refresh token expired',
        'directory not found',
        'access denied'
    )) {
        if (Test-RcloneTransientNetworkFailure -Text $permanentMessage) {
            throw "A permanent failure was incorrectly classified for retry: $permanentMessage"
        }
    }
    $retryAttempts = 0
    $retryResult = Invoke-RcloneTransientRetry -MaximumAttempts 3 -InitialDelaySeconds 0 -Operation {
        param($attempt)
        $script:retryAttempts++
        if ($attempt -lt 3) {
            return [pscustomobject]@{Succeeded=$false;Diagnostic='lookup fixture: no such host';State='retry'}
        }
        return [pscustomobject]@{Succeeded=$true;Diagnostic='';State='ready'}
    }
    if ($retryAttempts -ne 3 -or $retryResult.Attempts -ne 3 -or $retryResult.Outcome.State -ne 'ready') {
        throw "Transient AutoMount retry did not stop at the first successful attempt."
    }
    $permanentAttempts = 0
    $permanentResult = Invoke-RcloneTransientRetry -MaximumAttempts 3 -InitialDelaySeconds 0 -Operation {
        param($attempt)
        $script:permanentAttempts++
        return [pscustomobject]@{Succeeded=$false;Diagnostic='invalid_grant';State='permanent failure'}
    }
    if ($permanentAttempts -ne 1 -or $permanentResult.Attempts -ne 1) {
        throw "A permanent AutoMount failure was retried."
    }

    "PASS: preferences, Unicode persistence, atomic validation and bounded transient AutoMount retry."
} finally {
    if (Test-Path -LiteralPath $file) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($root)
}
