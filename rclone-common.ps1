function Get-ControlCenterSettings {
    param(
        [Parameter(Mandatory)]
        [string]$ProjectRoot
    )

    $values = [ordered]@{
        rcloneExecutable = ""
        logDirectory = "logs"
        unattendedRecovery = $false
        mountOptions = @(
            "--network-mode",
            "--vfs-cache-mode=writes",
            "--dir-cache-time=24h",
            "--no-console"
        )
    }

    $settingsPath = Join-Path $ProjectRoot "settings.json"
    if (Test-Path -LiteralPath $settingsPath -PathType Leaf) {
        try {
            $loaded = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 |
                ConvertFrom-Json -ErrorAction Stop
            foreach ($key in @($values.Keys)) {
                $property = $loaded.PSObject.Properties[$key]
                if ($property -and $null -ne $property.Value) {
                    $values[$key] = $property.Value
                }
            }
        }
        catch {
            throw "Could not read settings.json: $($_.Exception.Message)"
        }
    }

    if ($values.unattendedRecovery -isnot [bool]) {
        throw "settings.json property 'unattendedRecovery' must be a boolean."
    }

    return [pscustomobject]$values
}

function Resolve-ControlCenterPath {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$ProjectRoot
    )

    if ([System.IO.Path]::IsPathRooted($Path)) {
        return [System.IO.Path]::GetFullPath($Path)
    }

    return [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot $Path))
}

function Resolve-RcloneExecutable {
    param(
        [Parameter(Mandatory)]
        [string]$ProjectRoot,

        [Parameter(Mandatory)]
        [psobject]$Settings
    )

    if (-not [string]::IsNullOrWhiteSpace([string]$Settings.rcloneExecutable)) {
        $configuredExecutable = Resolve-ControlCenterPath `
            -Path $Settings.rcloneExecutable `
            -ProjectRoot $ProjectRoot
        if (Test-Path -LiteralPath $configuredExecutable -PathType Leaf) {
            return (Get-Item -LiteralPath $configuredExecutable).FullName
        }
        return $null
    }

    $candidates = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($env:RCLONE_EXE)) {
        $candidates.Add($env:RCLONE_EXE)
    }

    $command = Get-Command "rclone.exe" -ErrorAction SilentlyContinue
    if (-not $command) {
        $command = Get-Command "rclone" -ErrorAction SilentlyContinue
    }
    if ($command -and $command.Source) {
        $candidates.Add($command.Source)
    }

    $searchRoots = @($ProjectRoot, (Split-Path -Parent $ProjectRoot)) |
        Where-Object { $_ } |
        Select-Object -Unique
    foreach ($root in $searchRoots) {
        $candidates.Add((Join-Path $root "rclone.exe"))
        if (Test-Path -LiteralPath $root -PathType Container) {
            foreach ($directory in Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue) {
                $candidates.Add((Join-Path $directory.FullName "rclone.exe"))
            }
        }
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Get-Item -LiteralPath $candidate).FullName
        }
    }

    return $null
}

function Get-ConfiguredRemotes {
    param(
        [Parameter(Mandatory)]
        [string]$RcloneExecutable
    )

    $result = Invoke-RcloneTextCommand -RcloneExecutable $RcloneExecutable -Arguments @("listremotes")
    $output = @($result.Output)
    $exitCode = $result.ExitCode
    if ($exitCode -ne 0) {
        $details = ($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
        throw ("rclone listremotes failed with exit code $exitCode. $details".Trim())
    }

    $backendTypes = Get-RcloneBackendTypes -RcloneExecutable $RcloneExecutable
    $remotes = [System.Collections.Generic.List[object]]::new()
    $seenNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($line in $output) {
        $entry = $line.ToString()
        if (-not $entry.EndsWith(":")) {
            if (-not [string]::IsNullOrWhiteSpace($entry)) {
                Write-Warning "Ignoring unexpected output from rclone listremotes: $entry"
            }
            continue
        }

        $name = $entry.Substring(0, $entry.Length - 1)
        if ($seenNames.Add($name)) {
            $remotes.Add([pscustomobject]@{
                Name = $name
                Remote = $entry
                Backend = if ($backendTypes.ContainsKey($name)) { $backendTypes[$name] } else { $null }
            })
        }
    }

    return $remotes.ToArray()
}

function Get-RcloneBackendTypes {
    param(
        [Parameter(Mandatory)]
        [string]$RcloneExecutable
    )

    $types = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
    $result = Invoke-RcloneTextCommand -RcloneExecutable $RcloneExecutable -Arguments @("config", "redacted")
    $output = @($result.Output)
    if ($result.ExitCode -ne 0) {
        return $types
    }

    $currentRemote = $null
    foreach ($line in $output) {
        $text = $line.ToString()
        if ($text -match '^\[(?<name>.+)\]\s*$') {
            $currentRemote = $Matches.name
            continue
        }

        if ($currentRemote -and $text -match '^\s*type\s*=\s*(?<type>[A-Za-z0-9_-]+)\s*$') {
            $types[$currentRemote] = $Matches.type
            $currentRemote = $null
        }
    }

    return $types
}

function Invoke-RcloneTextCommand {
    param(
        [Parameter(Mandatory)]
        [string]$RcloneExecutable,

        [Parameter(Mandatory)]
        [string[]]$Arguments
    )

    $previousEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        $output = @(& $RcloneExecutable @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
        return [pscustomobject]@{
            Output = $output
            ExitCode = $exitCode
        }
    }
    finally {
        [Console]::OutputEncoding = $previousEncoding
    }
}

function Protect-DiagnosticText {
    param(
        [AllowNull()]
        [string]$Text
    )

    if ($null -eq $Text) {
        return $null
    }

    $safeText = [System.Text.RegularExpressions.Regex]::Replace(
        $Text,
        '(?i)\b(Bearer\s+)[A-Za-z0-9._~+/-]+=*',
        '$1[REDACTED]'
    )
    $safeText = [System.Text.RegularExpressions.Regex]::Replace(
        $safeText,
        '(?i)(["'']?(?:access[_-]?token|refresh[_-]?token|token|password|client[_-]?secret|secret|api[_-]?key|authorization|auth[_-]?code)["'']?\s*[:=]\s*["'']?)[^"''&,\s;}]+',
        '$1[REDACTED]'
    )
    $safeText = [System.Text.RegularExpressions.Regex]::Replace(
        $safeText,
        '(?i)([?&](?:access[_-]?token|refresh[_-]?token|token|password|client[_-]?secret|secret|api[_-]?key|code)=)[^&\s]+',
        '$1[REDACTED]'
    )
    $safeText = [System.Text.RegularExpressions.Regex]::Replace(
        $safeText,
        '(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b',
        '[REDACTED EMAIL]'
    )
    return [System.Text.RegularExpressions.Regex]::Replace(
        $safeText,
        '(?i)C:\\Users\\[^\\\s"]+',
        'C:\Users\[REDACTED]'
    )
}

function Test-RcloneTransientNetworkFailure {
    param(
        [AllowNull()]
        [string]$Text
    )

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $false
    }

    return $Text -match '(?i)(?:' +
        'no such host|' +
        'name (?:or service not known|resolution (?:failed|failure))|' +
        'temporary failure in name resolution|' +
        'network is unreachable|' +
        'no route to host|' +
        'connection (?:timed out|reset|refused)|' +
        'i/o timeout|' +
        'TLS handshake timeout|' +
        'server misbehaving|' +
        'temporary network failure' +
        ')'
}

function Invoke-RcloneTransientRetry {
    param(
        [Parameter(Mandatory)]
        [scriptblock]$Operation,

        [ValidateRange(1, 5)]
        [int]$MaximumAttempts = 3,

        [ValidateRange(0, 120)]
        [int]$InitialDelaySeconds = 5
    )

    $outcome = $null
    for ($attempt = 1; $attempt -le $MaximumAttempts; $attempt++) {
        try {
            $outcome = & $Operation $attempt
            if ($null -eq $outcome) {
                throw "The retry operation returned no outcome."
            }
        }
        catch {
            $message = Protect-DiagnosticText -Text $_.Exception.Message
            $outcome = [pscustomobject]@{
                Succeeded = $false
                Diagnostic = $message
                State = $message
            }
        }

        $succeeded = [bool](Get-ObjectPropertyValue -InputObject $outcome -Name "Succeeded" -DefaultValue $false)
        if ($succeeded) {
            return [pscustomobject]@{
                Attempts = $attempt
                Outcome = $outcome
            }
        }

        $diagnostic = [string](Get-ObjectPropertyValue -InputObject $outcome -Name "Diagnostic" -DefaultValue "")
        if ($attempt -ge $MaximumAttempts -or -not (Test-RcloneTransientNetworkFailure -Text $diagnostic)) {
            return [pscustomobject]@{
                Attempts = $attempt
                Outcome = $outcome
            }
        }

        if ($InitialDelaySeconds -gt 0) {
            $delay = [Math]::Min(30, $InitialDelaySeconds * [Math]::Pow(2, $attempt - 1))
            Start-Sleep -Seconds ([int]$delay)
        }
    }
}

function Get-ObjectPropertyValue {
    param(
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Name,

        [object]$DefaultValue = $null
    )

    if ($null -eq $InputObject) {
        return $DefaultValue
    }

    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) {
            return $InputObject[$Name]
        }
        return $DefaultValue
    }

    $property = $InputObject.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }

    return $DefaultValue
}

function ConvertTo-ControlCenterDateTime {
    param(
        [Parameter(Mandatory)]
        [object]$Value
    )

    if ($Value -is [DateTime]) {
        return $Value
    }

    $parsed = [DateTime]::MinValue
    $styles = [Globalization.DateTimeStyles]::AllowWhiteSpaces -bor
        [Globalization.DateTimeStyles]::RoundtripKind
    if ([DateTime]::TryParse(
            [string]$Value,
            [Globalization.CultureInfo]::InvariantCulture,
            $styles,
            [ref]$parsed
        )) {
        return $parsed
    }
    if ([DateTime]::TryParse(
            [string]$Value,
            [Globalization.CultureInfo]::CurrentCulture,
            [Globalization.DateTimeStyles]::AllowWhiteSpaces,
            [ref]$parsed
        )) {
        return $parsed
    }

    throw "Invalid dashboard timestamp: $Value"
}

function Test-RemoteRecoveryOutcome {
    param(
        [Parameter(Mandatory)]
        [object]$Status,

        [Parameter(Mandatory)]
        [string]$RemoteName,

        [Parameter(Mandatory)]
        [ValidateSet("Access", "Mount")]
        [string]$ExpectedOutcome
    )

    $remoteStatus = @($Status.remotes | Where-Object { $_.name -ceq $RemoteName }) |
        Select-Object -First 1
    if (-not $remoteStatus) {
        return $false
    }

    if ($ExpectedOutcome -eq "Access") {
        $accessStatus = Get-ObjectPropertyValue -InputObject $remoteStatus -Name "accessStatus"
        return $accessStatus -eq "available" -or
            (-not $accessStatus -and $remoteStatus.status -eq "Healthy")
    }

    return $remoteStatus.status -eq "Healthy" -and
        $remoteStatus.mounted -eq $true -and
        (Get-ObjectPropertyValue -InputObject $remoteStatus -Name "mountStatus") -eq "available"
}

function Write-AtomicJsonFile {
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [object]$Value,

        [int]$Depth = 12
    )

    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        New-Item -Path $directory -ItemType Directory -Force | Out-Null
    }

    $temporaryPath = "$Path.$([Guid]::NewGuid().ToString('N')).tmp"
    $backupPath = "$Path.$([Guid]::NewGuid().ToString('N')).bak"
    $json = $Value | ConvertTo-Json -Depth $Depth
    [System.IO.File]::WriteAllText(
        $temporaryPath,
        $json,
        (New-Object System.Text.UTF8Encoding($false))
    )

    try {
        if ([System.IO.File]::Exists($Path)) {
            [System.IO.File]::Replace($temporaryPath, $Path, $backupPath)
        }
        else {
            [System.IO.File]::Move($temporaryPath, $Path)
        }
    }
    finally {
        if ([System.IO.File]::Exists($temporaryPath)) {
            [System.IO.File]::Delete($temporaryPath)
        }
        if ([System.IO.File]::Exists($backupPath)) {
            [System.IO.File]::Delete($backupPath)
        }
    }
}

function Get-WindowsDriveLetterInventory {
    $inventory = [System.Collections.Generic.Dictionary[string, string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )
    $inventory["A:"] = "Reserved legacy drive letter"
    $inventory["B:"] = "Reserved legacy drive letter"

    foreach ($drive in [System.IO.DriveInfo]::GetDrives()) {
        if ($drive.Name -match "^([A-Za-z]:)") {
            $letter = $Matches[1].ToUpperInvariant()
            $inventory[$letter] = "Existing volume ($($drive.DriveType))"
        }
    }

    foreach ($drive in @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
        if ($drive.Root -match "^([A-Za-z]:)") {
            $letter = $Matches[1].ToUpperInvariant()
            if (-not $inventory.ContainsKey($letter)) {
                $inventory[$letter] = "Existing filesystem drive"
            }
        }
    }

    $logicalDisks = try {
        @(Get-CimInstance -ClassName Win32_LogicalDisk -ErrorAction Stop)
    }
    catch {
        # DriveInfo and FileSystem PSDrives above remain authoritative when CIM is unavailable.
        @()
    }
    foreach ($drive in $logicalDisks) {
        if ($drive.DeviceID -match "^[A-Za-z]:$") {
            $letter = $drive.DeviceID.ToUpperInvariant()
            if (-not $inventory.ContainsKey($letter)) {
                $type = switch ([int]$drive.DriveType) {
                    2 { "Removable drive" }
                    3 { "Local drive" }
                    4 { "Network drive" }
                    5 { "Optical drive" }
                    default { "Existing Windows drive" }
                }
                $inventory[$letter] = $type
            }
        }
    }

    foreach ($rootPath in @($env:SystemDrive, $env:SystemRoot)) {
        if ($rootPath -match "^([A-Za-z]:)") {
            $letter = $Matches[1].ToUpperInvariant()
            $inventory[$letter] = "Windows system drive"
        }
    }

    return $inventory
}

function Test-WinFspInstalled {
    $programRoots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -Unique
    foreach ($programRoot in $programRoots) {
        $driverPath = Join-Path $programRoot "WinFsp\bin\winfsp-x64.dll"
        if (Test-Path -LiteralPath $driverPath -PathType Leaf) {
            return $true
        }
    }

    $registryPaths = @(
        "HKLM:\SOFTWARE\WinFsp",
        "HKLM:\SOFTWARE\WOW6432Node\WinFsp",
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\WinFsp",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\WinFsp"
    )
    foreach ($registryPath in $registryPaths) {
        if (Test-Path -LiteralPath $registryPath) {
            return $true
        }
    }

    return $false
}

function Assert-WinFspInstalled {
    if (-not (Test-WinFspInstalled)) {
        throw "Windows drive mounts require WinFsp. Monitoring works without it. Install WinFsp from https://winfsp.dev/rel/ and then retry the mount action."
    }
}

function Assert-WindowsDriveLetterAvailable {
    param(
        [Parameter(Mandatory)]
        [ValidatePattern("^[A-Za-z]:?$")]
        [string]$Drive,

        [string]$IgnoreManagedDrive
    )

    $normalizedDrive = $Drive.TrimEnd(":").ToUpperInvariant() + ":"
    $inventory = Get-WindowsDriveLetterInventory
    if ($IgnoreManagedDrive -and
        [string]::Equals(
            $normalizedDrive,
            $IgnoreManagedDrive.TrimEnd(":").ToUpperInvariant() + ":",
            [System.StringComparison]::OrdinalIgnoreCase
        )) {
        return
    }
    if ($inventory.ContainsKey($normalizedDrive)) {
        throw "Drive $normalizedDrive is not available: $($inventory[$normalizedDrive])."
    }
}

function Get-ConfiguredMounts {
    param(
        [Parameter(Mandatory)]
        [string]$ProjectRoot,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Remotes
    )

    $mountsPath = Join-Path $ProjectRoot "mounts.json"
    $mountMap = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    if (-not (Test-Path -LiteralPath $mountsPath -PathType Leaf)) {
        return $mountMap
    }

    try {
        $configuration = Get-Content -LiteralPath $mountsPath -Encoding UTF8 -Raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Could not read mounts.json: $($_.Exception.Message)"
    }
    $mountsProperty = $configuration.PSObject.Properties["mounts"]
    if (-not $mountsProperty) {
        throw "mounts.json must contain a 'mounts' array."
    }

    $knownNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($remote in $Remotes) {
        [void]$knownNames.Add($remote.Name)
    }
    $usedDrives = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($mount in @($mountsProperty.Value)) {
        if (-not $mount) {
            throw "mounts.json cannot contain empty entries."
        }
        $remoteProperty = $mount.PSObject.Properties["remote"]
        $driveProperty = $mount.PSObject.Properties["drive"]
        $logFileProperty = $mount.PSObject.Properties["logFile"]
        $remoteName = if ($remoteProperty) { [string]$remoteProperty.Value } else { "" }
        $drive = if ($driveProperty) { ([string]$driveProperty.Value).Trim() } else { "" }
        if ([string]::IsNullOrWhiteSpace($remoteName) -or $drive -notmatch "^[A-Za-z]:?$") {
            throw "Each mounts.json entry must provide a configured remote name and a valid drive letter."
        }
        if (-not $knownNames.Contains($remoteName)) {
            Write-Warning "No configured remote matches mount mapping '$remoteName'; its drive remains managed for cleanup."
        }

        $drive = $drive.TrimEnd(":").ToUpperInvariant() + ":"
        if ($mountMap.ContainsKey($remoteName)) {
            throw "Remote '$remoteName' has more than one drive mapping in mounts.json."
        }
        if (-not $usedDrives.Add($drive)) {
            throw "Drive $drive is mapped to more than one Rclone remote in mounts.json."
        }

        $logFile = if ($logFileProperty) { [string]$logFileProperty.Value } else { "" }
        if ($logFile -and [System.IO.Path]::GetFileName($logFile) -ne $logFile) {
            throw "Mount logFile values must be file names, not paths."
        }
        $autoMount = Get-ObjectPropertyValue -InputObject $mount -Name "autoMount" -DefaultValue $false
        if ($autoMount -isnot [bool]) { throw "autoMount must be true or false for '$remoteName'." }
        $mountMap.Add($remoteName, [pscustomobject]@{
            Drive = $drive
            AutoMount = $autoMount
            LogFile = $logFile
        })
    }

    return $mountMap
}

function Get-RcloneLogFileName {
    param(
        [Parameter(Mandatory)]
        [string]$RemoteName,

        [string]$ConfiguredFileName
    )

    if (-not [string]::IsNullOrWhiteSpace($ConfiguredFileName)) {
        return $ConfiguredFileName
    }

    $safeName = $RemoteName -replace '[<>:"/\\|?*\x00-\x1f]', "_"
    $safeName = ($safeName -replace "\s+", "_").Trim(" ", ".")
    if ([string]::IsNullOrWhiteSpace($safeName)) {
        throw "Remote '$RemoteName' cannot be converted to a safe log file name."
    }

    return "$safeName.log"
}

function Get-MissionControlDesktopRuntimeStatus {
    param(
        [string]$DotNetRoot = (Join-Path $env:ProgramFiles "dotnet"),
        [string[]]$WebViewRuntimeRoots = @(
            (Join-Path ${env:ProgramFiles(x86)} "Microsoft\EdgeWebView\Application"),
            (Join-Path $env:ProgramFiles "Microsoft\EdgeWebView\Application"),
            (Join-Path $env:LOCALAPPDATA "Microsoft\EdgeWebView\Application")
        ),
        [switch]$SkipRegistryProbe
    )

    $missing = [System.Collections.Generic.List[string]]::new()
    $desktopRuntimeRoot = Join-Path $DotNetRoot "shared\Microsoft.WindowsDesktop.App"
    $desktopRuntimeVersions = 0
    if (Test-Path -LiteralPath $desktopRuntimeRoot -PathType Container) {
        $desktopRuntimeVersions = @(
            Get-ChildItem -LiteralPath $desktopRuntimeRoot -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '^10\.' }
        ).Count
    }
    if ($desktopRuntimeVersions -eq 0) {
        $missing.Add(".NET 10 Desktop Runtime (x64)")
    }

    $hasWebViewRuntime = $false
    foreach ($runtimeRoot in $WebViewRuntimeRoots) {
        if (-not (Test-Path -LiteralPath $runtimeRoot -PathType Container)) {
            continue
        }
        foreach ($versionDirectory in Get-ChildItem -LiteralPath $runtimeRoot -Directory -ErrorAction SilentlyContinue) {
            if ($versionDirectory.Name -match '^\d+\.\d+\.\d+\.\d+$' -and
                (Test-Path -LiteralPath (Join-Path $versionDirectory.FullName "msedgewebview2.exe") -PathType Leaf)) {
                $hasWebViewRuntime = $true
                break
            }
        }
        if ($hasWebViewRuntime) {
            break
        }
    }
    if (-not $hasWebViewRuntime -and -not $SkipRegistryProbe) {
        foreach ($registryPath in @(
            "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
            "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
            "HKCU:\Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}"
        )) {
            if (-not (Test-Path -LiteralPath $registryPath)) {
                continue
            }
            $runtime = Get-ItemProperty -LiteralPath $registryPath -ErrorAction SilentlyContinue
            if ($runtime.name -eq "Microsoft Edge WebView2 Runtime" -and $runtime.pv) {
                $hasWebViewRuntime = $true
                break
            }
        }
    }
    if (-not $hasWebViewRuntime) {
        $missing.Add("Microsoft Edge WebView2 Evergreen Runtime")
    }

    return [pscustomobject]@{
        Ready = $missing.Count -eq 0
        Missing = $missing.ToArray()
        DotNetDownload = "https://dotnet.microsoft.com/download/dotnet/10.0"
        WebViewDownload = "https://developer.microsoft.com/microsoft-edge/webview2/"
    }
}
