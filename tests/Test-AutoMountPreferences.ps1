[CmdletBinding()]
param()
$ErrorActionPreference = "Stop"
$root = Join-Path ([IO.Path]::GetTempPath()) ("MissionControl-AutoMount-" + [guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($root)
try {
    . (Join-Path (Split-Path $PSScriptRoot) "rclone-common.ps1")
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
    "PASS: legacy opt-out, explicit opt-in, Unicode, edited letter, disabled preference and invalid boolean."
} finally {
    if (Test-Path -LiteralPath $file) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($root)
}
