Set-StrictMode -Version Latest

function ConvertTo-MountPreferenceMap {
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

function Read-MountPreferenceDocument {
    param([Parameter(Mandatory)][string]$ProjectRoot)

    $path = Join-Path $ProjectRoot "mounts.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return [pscustomobject]@{
            Path = $path
            Document = [ordered]@{ mounts = @() }
            Mounts = @()
        }
    }

    try {
        $document = Get-Content -LiteralPath $path -Raw -Encoding UTF8 |
            ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Could not read mounts.json: $($_.Exception.Message)"
    }
    $mountsProperty = $document.PSObject.Properties["mounts"]
    if (-not $mountsProperty) {
        throw "mounts.json must contain a 'mounts' array."
    }
    return [pscustomobject]@{
        Path = $path
        Document = $document
        Mounts = @($mountsProperty.Value)
    }
}

function Get-MissionControlMountPreferences {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Remotes
    )

    $configured = Get-ConfiguredMounts -ProjectRoot $ProjectRoot -Remotes $Remotes
    $inventory = Get-WindowsDriveLetterInventory
    $preferences = [System.Collections.Generic.List[object]]::new()

    foreach ($remote in $Remotes) {
        $name = [string]$remote.Name
        $mapping = if ($configured.ContainsKey($name)) { $configured[$name] } else { $null }
        $currentDrive = if ($mapping) { [string]$mapping.Drive } else { $null }
        $usedByOtherMapping = [System.Collections.Generic.HashSet[string]]::new(
            [System.StringComparer]::OrdinalIgnoreCase
        )
        foreach ($otherName in $configured.Keys) {
            if (-not [string]::Equals($otherName, $name, [StringComparison]::Ordinal)) {
                [void]$usedByOtherMapping.Add([string]$configured[$otherName].Drive)
            }
        }

        $availableDrives = [System.Collections.Generic.List[string]]::new()
        foreach ($codePoint in 67..90) {
            $drive = "$([char]$codePoint):"
            if ($usedByOtherMapping.Contains($drive)) { continue }
            if ($inventory.ContainsKey($drive) -and $drive -ne $currentDrive) { continue }
            $availableDrives.Add($drive)
        }
        $preferences.Add([ordered]@{
            remote = $name
            drive = $currentDrive
            autoMount = [bool]($mapping -and $mapping.AutoMount)
            availableDrives = $availableDrives.ToArray()
        })
    }

    return $preferences.ToArray()
}

function Set-MissionControlMountPreference {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Remotes,
        [Parameter(Mandatory)][ValidateLength(1, 200)][string]$RemoteName,
        [AllowEmptyString()][string]$Drive,
        [Parameter(Mandatory)][bool]$AutoMount
    )

    $selectedRemote = @($Remotes | Where-Object {
        [string]::Equals([string]$_.Name, $RemoteName, [StringComparison]::Ordinal)
    })
    if ($selectedRemote.Count -ne 1) {
        throw [System.ArgumentException]::new("The selected remote is not in the current Rclone inventory.")
    }

    $normalizedDrive = ([string]$Drive).Trim()
    if ($normalizedDrive -eq "Monitoring only") { $normalizedDrive = "" }
    if ($normalizedDrive -and $normalizedDrive -notmatch "^[A-Za-z]:?$") {
        throw [System.ArgumentException]::new("Choose an available Windows drive letter or Monitoring only.")
    }
    if ($normalizedDrive) {
        $normalizedDrive = $normalizedDrive.TrimEnd(":").ToUpperInvariant() + ":"
    }
    elseif ($AutoMount) {
        throw [System.ArgumentException]::new("Automatic mounting requires a drive letter.")
    }

    # Validate the current document before editing it, including duplicate remotes and drives.
    $current = Get-ConfiguredMounts -ProjectRoot $ProjectRoot -Remotes $Remotes
    $document = Read-MountPreferenceDocument -ProjectRoot $ProjectRoot
    $existing = if ($current.ContainsKey($RemoteName)) { $current[$RemoteName] } else { $null }

    if ($normalizedDrive) {
        foreach ($otherName in $current.Keys) {
            if (-not [string]::Equals($otherName, $RemoteName, [StringComparison]::Ordinal) -and
                [string]::Equals([string]$current[$otherName].Drive, $normalizedDrive, [StringComparison]::OrdinalIgnoreCase)) {
                throw [System.ArgumentException]::new("Drive $normalizedDrive is already assigned to '$otherName'.")
            }
        }
        if ($existing -and $existing.Drive -eq $normalizedDrive) {
            Assert-WindowsDriveLetterAvailable -Drive $normalizedDrive -IgnoreManagedDrive $normalizedDrive
        }
        else {
            Assert-WindowsDriveLetterAvailable -Drive $normalizedDrive
        }
    }

    $updated = [System.Collections.Generic.List[object]]::new()
    $replaced = $false
    foreach ($mount in $document.Mounts) {
        $name = [string](Get-ObjectPropertyValue -InputObject $mount -Name "remote")
        if (-not [string]::Equals($name, $RemoteName, [StringComparison]::Ordinal)) {
            $updated.Add($mount)
            continue
        }
        $replaced = $true
        if ($normalizedDrive) {
            $entry = ConvertTo-MountPreferenceMap -InputObject $mount
            $entry["drive"] = $normalizedDrive
            $entry["autoMount"] = $AutoMount
            $updated.Add($entry)
        }
    }
    if (-not $replaced -and $normalizedDrive) {
        $updated.Add([ordered]@{
            remote = $RemoteName
            drive = $normalizedDrive
            autoMount = $AutoMount
        })
    }

    $newDocument = ConvertTo-MountPreferenceMap -InputObject $document.Document
    $newDocument["mounts"] = $updated.ToArray()
    Write-AtomicJsonFile -Path $document.Path -Value $newDocument -Depth 20

    return [pscustomobject]@{
        Remote = $RemoteName
        Drive = if ($normalizedDrive) { $normalizedDrive } else { $null }
        AutoMount = $AutoMount
        AnyAutoMount = @($updated | Where-Object {
            (Get-ObjectPropertyValue -InputObject $_ -Name "autoMount" -DefaultValue $false) -eq $true
        }).Count -gt 0
    }
}

function Set-MissionControlMountPreferences {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Remotes,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Preferences
    )

    if ($Preferences.Count -gt 200) {
        throw [System.ArgumentException]::new("No more than 200 remote mount preferences can be saved at once.")
    }

    $remoteNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($remote in $Remotes) {
        [void]$remoteNames.Add([string]$remote.Name)
    }
    $submittedNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $planned = [System.Collections.Generic.List[object]]::new()
    foreach ($preference in $Preferences) {
        if (-not $preference) {
            throw [System.ArgumentException]::new("Mount preferences cannot contain empty entries.")
        }
        $remoteName = [string](Get-ObjectPropertyValue -InputObject $preference -Name "remoteName")
        $driveValue = Get-ObjectPropertyValue -InputObject $preference -Name "drive"
        $autoMount = Get-ObjectPropertyValue -InputObject $preference -Name "autoMount"
        if ([string]::IsNullOrWhiteSpace($remoteName) -or $remoteName.Length -gt 200 -or
            -not $remoteNames.Contains($remoteName)) {
            throw [System.ArgumentException]::new("Every submitted remote must match the current Rclone inventory exactly.")
        }
        if (-not $submittedNames.Add($remoteName)) {
            throw [System.ArgumentException]::new("Remote '$remoteName' was submitted more than once.")
        }
        if ($null -ne $driveValue -and $driveValue -isnot [string]) {
            throw [System.ArgumentException]::new("The drive for '$remoteName' must be a drive-letter string or null.")
        }
        if ($autoMount -isnot [bool]) {
            throw [System.ArgumentException]::new("autoMount must be true or false for '$remoteName'.")
        }

        $drive = ([string]$driveValue).Trim()
        if ($drive -eq "Monitoring only") { $drive = "" }
        if ($drive -and $drive -notmatch "^[A-Za-z]:?$") {
            throw [System.ArgumentException]::new("Choose an available Windows drive letter or Monitoring only for '$remoteName'.")
        }
        if ($drive) {
            $drive = $drive.TrimEnd(":").ToUpperInvariant() + ":"
        }
        elseif ($autoMount) {
            throw [System.ArgumentException]::new("Automatic mounting requires a drive letter for '$remoteName'.")
        }
        $planned.Add([pscustomobject]@{
            RemoteName = $remoteName
            Drive = $drive
            AutoMount = [bool]$autoMount
        })
    }
    if ($submittedNames.Count -ne $remoteNames.Count) {
        throw [System.ArgumentException]::new("Submit one mount preference for every remote in the current Rclone inventory.")
    }

    # Validate the existing document before changing it and preserve mappings for
    # remotes that are temporarily absent from the current Rclone inventory.
    $current = Get-ConfiguredMounts -ProjectRoot $ProjectRoot -Remotes $Remotes
    $document = Read-MountPreferenceDocument -ProjectRoot $ProjectRoot
    $currentManagedDrives = [System.Collections.Generic.HashSet[string]]::new(
        [StringComparer]::OrdinalIgnoreCase
    )
    foreach ($mapping in $current.Values) {
        [void]$currentManagedDrives.Add([string]$mapping.Drive)
    }

    $usedDrives = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($mount in $document.Mounts) {
        $name = [string](Get-ObjectPropertyValue -InputObject $mount -Name "remote")
        if ($remoteNames.Contains($name)) { continue }
        $unknownDrive = [string](Get-ObjectPropertyValue -InputObject $mount -Name "drive")
        if ($unknownDrive) { [void]$usedDrives.Add($unknownDrive.TrimEnd(":").ToUpperInvariant() + ":") }
    }

    $inventory = Get-WindowsDriveLetterInventory
    foreach ($preference in $planned) {
        if (-not $preference.Drive) { continue }
        if (-not $usedDrives.Add($preference.Drive)) {
            throw [System.ArgumentException]::new("Drive $($preference.Drive) is assigned more than once.")
        }
        if ($inventory.ContainsKey($preference.Drive) -and
            -not $currentManagedDrives.Contains($preference.Drive)) {
            throw [System.ArgumentException]::new(
                "Drive $($preference.Drive) is not available: $($inventory[$preference.Drive])."
            )
        }
    }

    $plannedByName = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($preference in $planned) { $plannedByName.Add($preference.RemoteName, $preference) }
    $updated = [System.Collections.Generic.List[object]]::new()
    $writtenNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($mount in $document.Mounts) {
        $name = [string](Get-ObjectPropertyValue -InputObject $mount -Name "remote")
        if (-not $remoteNames.Contains($name)) {
            $updated.Add($mount)
            continue
        }
        $preference = $plannedByName[$name]
        [void]$writtenNames.Add($name)
        if (-not $preference.Drive) { continue }
        $entry = ConvertTo-MountPreferenceMap -InputObject $mount
        $entry["drive"] = $preference.Drive
        $entry["autoMount"] = $preference.AutoMount
        $updated.Add($entry)
    }
    foreach ($preference in $planned) {
        if (-not $preference.Drive -or $writtenNames.Contains($preference.RemoteName)) { continue }
        $updated.Add([ordered]@{
            remote = $preference.RemoteName
            drive = $preference.Drive
            autoMount = $preference.AutoMount
        })
    }

    $newDocument = ConvertTo-MountPreferenceMap -InputObject $document.Document
    $newDocument["mounts"] = $updated.ToArray()
    Write-AtomicJsonFile -Path $document.Path -Value $newDocument -Depth 20

    return [pscustomobject]@{
        MappedCount = @($planned | Where-Object Drive).Count
        AnyAutoMount = @($updated | Where-Object {
            (Get-ObjectPropertyValue -InputObject $_ -Name "autoMount" -DefaultValue $false) -eq $true
        }).Count -gt 0
        PreviousManagedDrives = @($currentManagedDrives | Sort-Object)
        Preferences = $planned.ToArray()
    }
}
