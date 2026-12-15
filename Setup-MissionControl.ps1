[CmdletBinding()]
param(
    [string]$ProjectRoot = $PSScriptRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
$CommonScript = Join-Path $ProjectRoot "rclone-common.ps1"
if (-not (Test-Path -LiteralPath $CommonScript -PathType Leaf)) {
    throw "Mission Control helper module was not found: $CommonScript"
}
. $CommonScript

$rcloneExe = Join-Path $ProjectRoot "rclone.exe"
if (-not (Test-Path -LiteralPath $rcloneExe -PathType Leaf)) {
    throw "rclone.exe must be beside the installed Mission Control scripts: $rcloneExe"
}

function Get-SetupRemoteInventory {
    try {
        return ,@(Get-ConfiguredRemotes -RcloneExecutable $rcloneExe)
    }
    catch {
        Write-Host "Remote discovery failed: $($_.Exception.Message)" -ForegroundColor Red
        return $null
    }
}

function Invoke-RcloneConfigEditor {
    Write-Host "Opening Rclone configuration with the colocated executable and current Windows account."
    & $rcloneExe config
    if ($LASTEXITCODE -ne 0) {
        throw "rclone config exited with code $LASTEXITCODE."
    }
}

function ConvertTo-SetupOrderedMap {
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

$remoteDefinitions = Get-SetupRemoteInventory
if ($null -eq $remoteDefinitions) {
    $retryConfig = Read-Host "Open rclone config to repair discovery and retry? [y/N]"
    if ($retryConfig -match "^(?i)y(es)?$") {
        Invoke-RcloneConfigEditor
        $remoteDefinitions = Get-SetupRemoteInventory
    }
    if ($null -eq $remoteDefinitions) {
        throw "Rclone remote discovery is still unavailable. No mount preferences were changed."
    }
}

if ($remoteDefinitions.Count -eq 0) {
    Write-Host "No Rclone remotes are configured."
    $openConfig = Read-Host "Open rclone config to add a remote? [y/N]"
    if ($openConfig -match "^(?i)y(es)?$") {
        Invoke-RcloneConfigEditor
        $remoteDefinitions = Get-SetupRemoteInventory
        if ($null -eq $remoteDefinitions) {
            throw "Remote discovery failed after rclone config exited."
        }
    }
}
elseif ((Read-Host "Open rclone config to add or edit remotes before continuing? [y/N]") -match "^(?i)y(es)?$") {
    Invoke-RcloneConfigEditor
    $remoteDefinitions = Get-SetupRemoteInventory
    if ($null -eq $remoteDefinitions) {
        throw "Remote discovery failed after rclone config exited."
    }
}

if ($remoteDefinitions.Count -eq 0) {
    Write-Host "No remotes are configured. Monitoring setup remains available; add remotes later with Setup-MissionControl.ps1."
    return
}

Write-Host ""
Write-Host "Discovered remotes from rclone listremotes:"
foreach ($remote in $remoteDefinitions) {
    Write-Host "  $($remote.Name)"
}

$mountsPath = Join-Path $ProjectRoot "mounts.json"
$existingConfiguration = if (Test-Path -LiteralPath $mountsPath -PathType Leaf) {
    Get-Content -LiteralPath $mountsPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
}
else {
    [pscustomobject]@{ mounts = @() }
}
$mountsProperty = $existingConfiguration.PSObject.Properties["mounts"]
if (-not $mountsProperty -or $mountsProperty.Value -isnot [System.Array]) {
    throw "mounts.json must contain a mounts array. No changes were made."
}

$mappingByRemote = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
$claimedLetters = [System.Collections.Generic.Dictionary[string, string]]::new(
    [System.StringComparer]::OrdinalIgnoreCase
)
foreach ($mapping in @($mountsProperty.Value)) {
    $mappingRemote = Get-ObjectPropertyValue -InputObject $mapping -Name "remote"
    $mappingDrive = Get-ObjectPropertyValue -InputObject $mapping -Name "drive"
    if (-not $mapping -or [string]::IsNullOrWhiteSpace([string]$mappingRemote) -or
        [string]::IsNullOrWhiteSpace([string]$mappingDrive)) {
        throw "mounts.json contains an incomplete mapping. No changes were made."
    }
    $remoteName = [string]$mappingRemote
    $drive = ([string]$mappingDrive).Trim().TrimEnd(":").ToUpperInvariant() + ":"
    if ($mappingByRemote.ContainsKey($remoteName)) {
        throw "mounts.json contains more than one mapping for '$remoteName'. No changes were made."
    }
    if ($claimedLetters.ContainsKey($drive)) {
        throw "Drive $drive is mapped to both '$($claimedLetters[$drive])' and '$remoteName'. No changes were made."
    }
    $mappingByRemote.Add($remoteName, $mapping)
    $claimedLetters.Add($drive, $remoteName)
}

$driveInventory = Get-WindowsDriveLetterInventory
Write-Host ""
Write-Host "Occupied or reserved Windows drive letters:"
foreach ($drive in @($driveInventory.Keys | Sort-Object)) {
    Write-Host "  $drive - $($driveInventory[$drive])"
}
foreach ($drive in @($claimedLetters.Keys | Sort-Object)) {
    Write-Host "  $drive - reserved for configured remote '$($claimedLetters[$drive])'"
}
Write-Host "Drive mapping is optional. Press Enter to keep the current value; enter - to remove a mapping."

$updatedMappings = [System.Collections.Generic.List[object]]::new()
$handledNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
$mountsOptedIn = $false
foreach ($remote in $remoteDefinitions) {
    $remoteName = $remote.Name
    $currentMapping = if ($mappingByRemote.ContainsKey($remoteName)) { $mappingByRemote[$remoteName] } else { $null }
    $currentDrive = if ($currentMapping) {
        ([string](Get-ObjectPropertyValue -InputObject $currentMapping -Name "drive")).Trim().TrimEnd(":").ToUpperInvariant() + ":"
    }
    else {
        ""
    }

    while ($true) {
        $displayCurrent = if ($currentDrive) { $currentDrive } else { "monitoring only" }
        $answer = Read-Host "Drive for '$remoteName' [$displayCurrent]"
        if ([string]::IsNullOrWhiteSpace($answer)) {
            if ($currentMapping) {
                $updatedMappings.Add($currentMapping)
                $mountsOptedIn = $true
            }
            break
        }

        if ($answer.Trim() -eq "-") {
            if ($currentMapping) {
                $claimedLetters.Remove($currentDrive)
            }
            break
        }

        $normalizedDrive = $answer.Trim().TrimEnd(":").ToUpperInvariant() + ":"
        if ($normalizedDrive -notmatch "^[A-Z]:$") {
            Write-Host "Enter one Windows drive letter such as R:, Enter, or -." -ForegroundColor Yellow
            continue
        }
        if ($currentDrive -and $normalizedDrive -eq $currentDrive) {
            $updatedMappings.Add($currentMapping)
            $mountsOptedIn = $true
            break
        }
        if ($claimedLetters.ContainsKey($normalizedDrive)) {
            Write-Host "Drive $normalizedDrive is already assigned to '$($claimedLetters[$normalizedDrive])'." -ForegroundColor Yellow
            continue
        }
        try {
            Assert-WindowsDriveLetterAvailable -Drive $normalizedDrive
        }
        catch {
            Write-Host $_.Exception.Message -ForegroundColor Yellow
            continue
        }

        if ($currentMapping) {
            $newMapping = ConvertTo-SetupOrderedMap -InputObject $currentMapping
            $newMapping["drive"] = $normalizedDrive
        }
        else {
            $newMapping = [ordered]@{
                remote = $remoteName
                drive = $normalizedDrive
            }
        }
        $updatedMappings.Add($newMapping)
        $claimedLetters[$normalizedDrive] = $remoteName
        $mountsOptedIn = $true
        break
    }

    $handledNames.Add($remoteName) | Out-Null
}

# Keep mappings for remotes that are temporarily absent from listremotes.
foreach ($mapping in @($mountsProperty.Value)) {
    $mappingRemote = [string](Get-ObjectPropertyValue -InputObject $mapping -Name "remote")
    if (-not $handledNames.Contains($mappingRemote)) {
        $updatedMappings.Add($mapping)
    }
}

if (-not $mountsOptedIn -and $updatedMappings.Count -eq 0) {
    Write-Host "No drive mappings selected. No WinFsp installation is required; monitoring setup is ready."
}
elseif (-not (Test-WinFspInstalled)) {
    Write-Warning "Drive mappings can be saved, but Windows drive mounts require WinFsp. Monitoring and health checks work without it. Install WinFsp from https://winfsp.dev/rel/ before choosing Restart mounts."
}

$save = Read-Host "Save these drive preferences to mounts.json? [Y/n]"
if ($save -match "^(?i)n(o)?$") {
    Write-Host "No mount preferences were changed."
    return
}

$newConfiguration = ConvertTo-SetupOrderedMap -InputObject $existingConfiguration
$newConfiguration["mounts"] = $updatedMappings.ToArray()
Write-AtomicJsonFile -Path $mountsPath -Value $newConfiguration -Depth 10
Write-Host "Saved $($updatedMappings.Count) drive mapping(s). No mounts were started."
