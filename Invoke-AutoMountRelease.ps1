#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Legacy = 'C:\Rclone\rclone-v1.75.2-windows-amd64',
    [string]$DotNet,
    [switch]$ResumeMigratedInstallation
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$tag = 'v0.1.8-alpha-3'
$repo = 'User-4945/rclone-mission-control'
$app = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs\Rclone Mission Control'
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\RcloneMissionControl'
$rclone = Join-Path $Legacy 'rclone.exe'
function Require($condition,[string]$reason) { if (!$condition) { throw $reason } }
function Native([string]$command,[string[]]$argv) {
    & $command @argv
    if ($LASTEXITCODE -ne 0) { throw "$command exited with $LASTEXITCODE" }
}
function ReadJson($path) { Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json }
function Hash($path) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }
function Get-RcloneConfigInvariantHash([string]$path) {
    $normalized = foreach ($line in [IO.File]::ReadAllLines($path,[Text.Encoding]::UTF8)) {
        if ($line -match '^\s*token\s*=\s*(\{.*\})\s*$') {
            try {
                $token = $Matches[1] | ConvertFrom-Json -ErrorAction Stop
                foreach ($volatileName in 'access_token','expiry','expires_in','id_token') {
                    if ($token.PSObject.Properties[$volatileName]) {
                        $token.PSObject.Properties.Remove($volatileName)
                    }
                }
                'token = ' + ($token | ConvertTo-Json -Compress -Depth 20)
                continue
            } catch { }
        }
        $line.TrimEnd()
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($normalized -join "`n"))
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return (($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join '').ToUpperInvariant() }
    finally { $sha.Dispose() }
}
function Assert-LiveRclonePreserved(
    [string]$config,
    [string]$beforeExe,
    [string]$beforeConfig,
    [string]$beforeInvariant
) {
    Require ((Hash $rclone) -eq $beforeExe) 'Live rclone.exe changed during Mission Control installation.'
    $afterConfig = Hash $config
    if ($afterConfig -ne $beforeConfig) {
        Require ((Get-RcloneConfigInvariantHash $config) -eq $beforeInvariant) `
            'Live rclone.conf changed beyond OAuth runtime token fields during Mission Control installation.'
        Write-Host 'PASS: rclone.conf static settings are unchanged; an existing Rclone process rotated OAuth runtime token fields.'
        return $false
    }
    Write-Host 'PASS: rclone.exe and rclone.conf remained byte-for-byte unchanged.'
    return $true
}
function CheckRegistration {
    $entry = Get-ItemProperty -LiteralPath $key
    Require ($entry.DisplayName -ceq 'Rclone Mission Control' -and $entry.DisplayVersion -ceq $tag.Substring(1) -and $entry.InstallLocation -eq $app) 'Installed Apps metadata mismatch.'
    Require ($entry.UninstallString.Contains(('"' + (Join-Path $app 'Uninstall-MissionControl.ps1') + '"'))) 'Uninstall command mismatch.'
}
function CheckMappings($path,$config) {
    $rows = @((ReadJson $path).mounts)
    Require ($rows.Count -eq 8) 'Expected exactly eight mapped remotes.'
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $letters = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $inventory = @(Native $rclone @('--config',$config,'listremotes'))
    foreach ($row in $rows) {
        $target = $row.remote + ':'
        Require ($target -cin $inventory -and $names.Add($target)) 'Missing or duplicate mapped remote.'
        Require ($row.drive -match '^[C-Z]:?$' -and $letters.Add($row.drive.TrimEnd(':'))) 'Invalid or duplicate mapped drive.'
        Native $rclone @('--config',$config,'lsf',$target,'--max-depth','1','--retries','1','--low-level-retries','1','--timeout','20s') | Out-Null
    }
    Write-Host 'PASS: eight distinct mapped remotes responded to root listings.'
}
function GetMappedDriveState($path) {
    $result = @{}
    foreach ($row in @((ReadJson $path).mounts)) {
        $drive = $row.drive.TrimEnd(':').ToUpperInvariant() + ':'
        $result[$drive] = [IO.Directory]::Exists("$drive\")
    }
    return $result
}
function CreateStartMenuShortcut([string]$backupDirectory) {
    $programs = [Environment]::GetFolderPath('Programs')
    Require (![string]::IsNullOrWhiteSpace($programs)) 'The current user Start menu folder is unavailable.'
    $shortcut = Join-Path $programs 'Rclone Mission Control.lnk'
    if (Test-Path -LiteralPath $shortcut -PathType Leaf) {
        Copy-Item -LiteralPath $shortcut -Destination (Join-Path $backupDirectory 'Rclone Mission Control.previous.lnk') -Force
    }
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    $link.TargetPath = Join-Path $app 'MissionControl.Desktop.exe'
    $link.WorkingDirectory = $app
    $link.Description = 'Rclone Mission Control'
    $link.IconLocation = (Join-Path $app 'mission-control.ico') + ',0'
    $link.Save()
    $verified = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
    Require ($verified.TargetPath -eq (Join-Path $app 'MissionControl.Desktop.exe') -and
        $verified.WorkingDirectory -eq $app) 'The migrated Start menu shortcut did not verify.'
}

if ($ResumeMigratedInstallation) {
    Require (Test-Path -LiteralPath $app -PathType Container) 'There is no migrated Mission Control installation to resume.'
    $manifest = ReadJson (Join-Path $app 'mission-control-install.json')
    $settings = ReadJson (Join-Path $app 'settings.json')
    Require ($manifest.product -ceq 'Rclone Mission Control' -and $manifest.version -ceq $tag.Substring(1) -and
        [IO.Path]::GetFullPath([string]$settings.rcloneExecutable) -eq [IO.Path]::GetFullPath($rclone)) `
        'The installed application is not the migrated v0.1.8-alpha-3 build. Refusing resume.'
    $base = "Rclone-Mission-Control-$tag"
    $work = Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'RcloneMissionControl\Validation') -Directory |
        Where-Object {
            (Test-Path -LiteralPath (Join-Path $_.FullName "artifacts\$base-Setup.exe") -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName "artifacts\$base.zip") -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName 'payload\Install-MissionControl.ps1') -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $_.FullName 'legacy-backup\mounts.json') -PathType Leaf)
        } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    Require ($null -ne $work) 'The completed disposable-test artifacts could not be found. Refusing resume.'
    $work = $work.FullName
    $out = Join-Path $work 'artifacts'
    $payload = Join-Path $work 'payload'
    $backup = Join-Path $work 'legacy-backup'
    $exe = Join-Path $out "$base-Setup.exe"
    $zip = Join-Path $out "$base.zip"
    $originalConfig = $env:RCLONE_CONFIG
    Push-Location $PSScriptRoot
    try {
        CheckRegistration
        Require ((Hash (Join-Path $app 'mounts.json')) -eq (Hash (Join-Path $backup 'mounts.json'))) 'The migrated drive mappings no longer match their verified backup.'
        $config = @(Native $rclone @('config','file'))[-1].Trim()
        $privateConfig = Join-Path $work 'resume-private-check.conf'
        Copy-Item -LiteralPath $config -Destination $privateConfig -Force
        try {
            CheckMappings (Join-Path $app 'mounts.json') $privateConfig
            $beforeExe = Hash $rclone
            $beforeConfig = Hash $config
            $beforeInvariant = Get-RcloneConfigInvariantHash $config
            $beforeMounts = GetMappedDriveState (Join-Path $app 'mounts.json')
            & (Join-Path $payload 'Install-MissionControl.ps1') -SourcePath $payload -RcloneInstallPath $Legacy -ApplicationDirectory $app -ImportLegacySettings -Force
            $configExact = Assert-LiveRclonePreserved $config $beforeExe $beforeConfig $beforeInvariant
            CheckRegistration
            Require ((ReadJson (Join-Path $app 'settings.json')).rcloneExecutable -eq $rclone) 'Migrated Rclone path is incorrect.'
            Require ((Hash (Join-Path $app 'mounts.json')) -eq (Hash (Join-Path $backup 'mounts.json'))) 'Mapping migration mismatch.'
            foreach ($stateName in 'status.json','recovery-state.json','notification-state.json') {
                $savedState = Join-Path $backup $stateName
                if (Test-Path -LiteralPath $savedState -PathType Leaf) {
                    Require ((Hash (Join-Path $app $stateName)) -eq (Hash $savedState)) "State migration mismatch for $stateName."
                }
            }
            $afterMounts = GetMappedDriveState (Join-Path $app 'mounts.json')
            foreach ($drive in $beforeMounts.Keys) {
                Require ($afterMounts[$drive] -eq $beforeMounts[$drive]) "Mapped drive availability changed for $drive."
            }
            CreateStartMenuShortcut $backup
        } finally { if (Test-Path -LiteralPath $privateConfig) { [IO.File]::Delete($privateConfig) } }
        $report = [ordered]@{
            result='passed'; version=$tag; completedAt=(Get-Date).ToString('o')
            validationDirectory=$work; applicationDirectory=$app; mappedRemotesVerified=8
            exe=[ordered]@{path=$exe;sha256=(Hash $exe)}
            zip=[ordered]@{path=$zip;sha256=(Hash $zip)}
            liveRcloneExecutableSha256=(Hash $rclone)
            configByteForBytePreserved=[bool]$configExact
            configStaticSettingsPreserved=$true
            legacyCleanupPerformed=$false
        }
        $reportPath = Join-Path $work 'validation-report.json'
        [IO.File]::WriteAllText($reportPath,($report | ConvertTo-Json -Depth 10),[Text.UTF8Encoding]::new($false))
        Write-Host ''; Write-Host 'VALIDATION PASSED'; Write-Host "Report: $reportPath"
        Write-Host "EXE SHA-256: $($report.exe.sha256)"; Write-Host "ZIP SHA-256: $($report.zip.sha256)"
        Write-Host 'Legacy cleanup was not performed. Return this success block to Codex for GitHub publication.'
    } finally { $env:RCLONE_CONFIG=$originalConfig; Pop-Location }
    return
}

$work = Join-Path $env:LOCALAPPDATA ('RcloneMissionControl\Validation\' + [guid]::NewGuid())
$fixture = Join-Path $work 'fixture'
$data = Join-Path $work 'data'
$programs = Join-Path $work 'start-menu'
$startup = Join-Path $work 'startup'
$out = Join-Path $work 'artifacts'
foreach ($folder in $fixture,$data,$programs,$startup,$out) { [void][IO.Directory]::CreateDirectory($folder) }
Write-Host "Private validation directory: $work"

if (Test-Path -LiteralPath $app -PathType Container) {
    $manifestPath = Join-Path $app 'mission-control-install.json'
    $settingsPath = Join-Path $app 'settings.json'
    Require ((Test-Path -LiteralPath $manifestPath -PathType Leaf) -and
        (Test-Path -LiteralPath $settingsPath -PathType Leaf)) `
        'An unrecognized independent installation exists. Refusing fixture recovery.'
    $manifest = ReadJson $manifestPath
    $existingSettings = ReadJson $settingsPath
    $validationRoot = [regex]::Escape((Join-Path $env:LOCALAPPDATA 'RcloneMissionControl\Validation'))
    $fixturePattern = '^' + $validationRoot + '\\[^\\]+\\fixture\\rclone\.exe$'
    Require ($manifest.product -ceq 'Rclone Mission Control' -and
        [string]$existingSettings.rcloneExecutable -match $fixturePattern) `
        'A non-fixture independent installation exists. Refusing to replace it.'
    $fixtureExecutable = [string]$existingSettings.rcloneExecutable
    Get-Process -Name rclone -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $fixtureExecutable } |
        Stop-Process -Force
    & (Join-Path $app 'Uninstall-MissionControl.ps1') -Confirm:$false
    Require (-not (Test-Path -LiteralPath $key)) 'Fixture Installed Apps registration was not removed.'
    Move-Item -LiteralPath $app -Destination (Join-Path $work 'recovered-fixture')
    Write-Host 'Recovered the disposable installation left by the previous failed validation.'
}
Require (!(Test-Path -LiteralPath $app) -and !(Test-Path -LiteralPath $key)) `
    'Independent installation or registration already exists. Refusing to replace it with a fixture.'
if ([string]::IsNullOrWhiteSpace($DotNet)) {
    $cachedSdk = Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'RcloneMissionControl\Validation') `
        -Filter 'dotnet.exe' -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -like '*\dotnet-sdk\dotnet.exe' } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    if ($cachedSdk -and @(& $cachedSdk.FullName --list-sdks 2>$null) -match '^10\.') {
        $DotNet = $cachedSdk.FullName
        Write-Host "Using cached private .NET SDK: $DotNet"
    }
}
if ([string]::IsNullOrWhiteSpace($DotNet) -or
    -not (Test-Path -LiteralPath $DotNet -PathType Leaf) -or
    -not (@(& $DotNet --list-sdks 2>$null) -match '^10\.')) {
    $sdk = Join-Path $work 'dotnet-sdk'
    $installer = Join-Path $work 'dotnet-install.ps1'
    Write-Host 'Downloading the official Microsoft dotnet-install script for a private .NET 10 SDK...'
    Invoke-WebRequest -Uri 'https://dot.net/v1/dotnet-install.ps1' -OutFile $installer -UseBasicParsing
    & $installer -Channel '10.0' -Quality 'GA' -InstallDir $sdk -NoPath
    $DotNet = Join-Path $sdk 'dotnet.exe'
}
Require (@(& $DotNet --list-sdks) -match '^10\.') 'The selected dotnet executable does not provide a .NET 10 SDK.'
Push-Location $PSScriptRoot
$originalConfig = $env:RCLONE_CONFIG
try {
    & ./Build-Installer.ps1 -DotNetPath $DotNet -OutputDirectory $out
    $base = "Rclone-Mission-Control-$tag"
    $exe = Join-Path $out "$base-Setup.exe"
    $zip = Join-Path $out "$base.zip"
    $payload = Join-Path $work 'payload'
    Expand-Archive -LiteralPath $zip -DestinationPath $payload
    & ./tests/Test-AutoMountPreferences.ps1
    & ./tests/Test-WindowsSetup.ps1 -RcloneExecutable $rclone -ExpectedDetectedRoot $Legacy
    & ./tests/Test-WindowsInstall.ps1 -RcloneExecutable $rclone
    $copy = Join-Path $fixture 'rclone.exe'
    Copy-Item -LiteralPath $rclone -Destination $copy
    $env:RCLONE_CONFIG = Join-Path $fixture 'synthetic.conf'
    [IO.File]::WriteAllText($env:RCLONE_CONFIG,"[Fixture]`r`ntype = alias`r`nremote = $data`r`n")
    $marker = [guid]::NewGuid().ToString()
    [IO.File]::WriteAllText((Join-Path $data 'probe.txt'),$marker)
    . ./rclone-common.ps1
    $occupied = Get-WindowsDriveLetterInventory
    $drive = 90..70 | ForEach-Object { "$([char]$_):" } | Where-Object { !$occupied.ContainsKey($_) } | Select-Object -First 1
    Require ($null -ne $drive) 'No disposable drive available.'
    Write-Host "GUI test: keep the fixture folder, assign Fixture to $drive, clear Keep saved drive mappings, install, and choose No when asked to open Mission Control."
    Write-Host 'The terminal waits while the setup window is open. If it is hidden, use Alt+Tab to select Rclone Mission Control Setup.'
    $process = Start-Process $exe -ArgumentList ('--test-install "{0}" "{1}"' -f $fixture,$programs) -PassThru -Wait
    Require ($process.ExitCode -eq 0) 'GUI setup failed.'
    CheckRegistration
    $settings = ReadJson (Join-Path $app 'settings.json')
    Require ($settings.rcloneExecutable -eq $copy) 'GUI did not install against the isolated Rclone.'
    # The local alias fixture is intentionally mounted as a fixed drive. Network mode can
    # place a WinFsp drive in a different Windows token and does not represent cloud access.
    $settings.mountOptions = @('--vfs-cache-mode=off','--no-console')
    Write-AtomicJsonFile -Path (Join-Path $app 'settings.json') -Value $settings
    $mountFile = Join-Path $app 'mounts.json'
    $prefs = ReadJson $mountFile
    Require (@($prefs.mounts).Count -eq 1 -and $prefs.mounts[0].remote -ceq 'Fixture' -and $prefs.mounts[0].drive -eq $drive) 'GUI drive assignment failed.'
    $prefs.mounts[0] | Add-Member -Force -NotePropertyName autoMount -NotePropertyValue $true
    Write-AtomicJsonFile -Path $mountFile -Value $prefs
    try {
        & (Join-Path $app 'Set-MissionControlStartup.ps1') Enable -MountDrives -StartupDirectory $startup
        $link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $startup 'Rclone Mission Control.lnk'))
        foreach ($pass in 1,2) {
            $signIn = Start-Process -FilePath $link.TargetPath -ArgumentList $link.Arguments -WorkingDirectory $link.WorkingDirectory -WindowStyle Hidden -PassThru
            if (-not $signIn.WaitForExit(90000)) {
                Stop-Process -Id $signIn.Id -Force -ErrorAction SilentlyContinue
                throw 'Sign-in launcher did not exit within 90 seconds.'
            }
            $signIn.Refresh()
            if ($signIn.ExitCode -ne 0) {
                $autoMountStatus = Join-Path $app 'automount-status.json'
                $details = if (Test-Path -LiteralPath $autoMountStatus -PathType Leaf) {
                    Get-Content -LiteralPath $autoMountStatus -Raw -Encoding UTF8
                } else { 'automount-status.json was not written.' }
                throw "Sign-in launcher failed with exit code $($signIn.ExitCode). $details"
            }
            Require ([IO.File]::ReadAllText("$drive\probe.txt") -ceq $marker) 'Disposable drive content mismatch.'
            $owned = @(Get-Process -Name rclone -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $copy })
            Require ($owned.Count -eq 1) 'Expected one fixture mount process.'
        }
    } finally {
        Get-Process -Name rclone -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $copy } | Stop-Process -Force
        $env:RCLONE_CONFIG = $originalConfig
    }
    $deadline = (Get-Date).AddSeconds(20)
    while ([IO.Directory]::Exists("$drive\") -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 250 }
    Require (![IO.Directory]::Exists("$drive\")) 'Fixture drive is still mounted.'
    & (Join-Path $app 'Uninstall-MissionControl.ps1') -Confirm:$false
    Require (!(Test-Path $key) -and !(Test-Path (Join-Path $app 'MissionControl.Desktop.exe'))) 'Fixture uninstall failed.'
    # Preserve the entire newly created fixture residue. The real legacy folder is never a move target.
    $residue = Join-Path $work 'uninstalled-fixture'
    Require ((Split-Path $app -Parent) -eq (Join-Path $env:LOCALAPPDATA 'Programs') -and (Split-Path $residue -Parent) -eq $work) 'Unexpected fixture paths.'
    Move-Item -LiteralPath $app -Destination $residue
    $backup = Join-Path $work 'legacy-backup'
    [void][IO.Directory]::CreateDirectory($backup)
    foreach ($name in 'settings.json','mounts.json','status.json','recovery-state.json','notification-state.json') {
        $source = Join-Path $Legacy $name
        if (Test-Path -LiteralPath $source -PathType Leaf) {
            Copy-Item -LiteralPath $source -Destination $backup
            Require ((Hash $source) -eq (Hash (Join-Path $backup $name))) "Backup verification failed for $name."
        }
    }
    $config = @(Native $rclone @('config','file'))[-1].Trim()
    $privateConfig = Join-Path $work 'private-check.conf'
    Copy-Item -LiteralPath $config -Destination $privateConfig
    try {
        CheckMappings (Join-Path $backup 'mounts.json') $privateConfig
        $beforeExe = Hash $rclone
        $beforeConfig = Hash $config
        $beforeInvariant = Get-RcloneConfigInvariantHash $config
        $beforeMounts = GetMappedDriveState (Join-Path $backup 'mounts.json')
        & (Join-Path $payload 'Install-MissionControl.ps1') -SourcePath $payload -RcloneInstallPath $Legacy -ApplicationDirectory $app -ImportLegacySettings -Force
        CheckRegistration
        Require ((ReadJson (Join-Path $app 'settings.json')).rcloneExecutable -eq $rclone) 'Migrated Rclone path is incorrect.'
        Require ((Hash (Join-Path $app 'mounts.json')) -eq (Hash (Join-Path $backup 'mounts.json'))) 'Mapping migration mismatch.'
        foreach ($stateName in 'status.json','recovery-state.json','notification-state.json') {
            $savedState = Join-Path $backup $stateName
            if (Test-Path -LiteralPath $savedState -PathType Leaf) {
                Require ((Hash (Join-Path $app $stateName)) -eq (Hash $savedState)) "State migration mismatch for $stateName."
            }
        }
        CheckMappings (Join-Path $app 'mounts.json') $privateConfig
        $afterMounts = GetMappedDriveState (Join-Path $app 'mounts.json')
        foreach ($drive in $beforeMounts.Keys) {
            Require ($afterMounts[$drive] -eq $beforeMounts[$drive]) "Mapped drive availability changed for $drive."
        }
        $configExact = Assert-LiveRclonePreserved $config $beforeExe $beforeConfig $beforeInvariant
        CreateStartMenuShortcut $backup
    } finally { if (Test-Path -LiteralPath $privateConfig) { [IO.File]::Delete($privateConfig) } }

    $report = [ordered]@{
        result = 'passed'
        version = $tag
        completedAt = (Get-Date).ToString('o')
        validationDirectory = $work
        applicationDirectory = $app
        mappedRemotesVerified = 8
        exe = [ordered]@{ path=$exe; sha256=(Hash $exe) }
        zip = [ordered]@{ path=$zip; sha256=(Hash $zip) }
        liveRcloneExecutableSha256 = (Hash $rclone)
        configByteForBytePreserved = [bool]$configExact
        configStaticSettingsPreserved = $true
        legacyCleanupPerformed = $false
    }
    $reportPath = Join-Path $work 'validation-report.json'
    [IO.File]::WriteAllText($reportPath,($report | ConvertTo-Json -Depth 10),[Text.UTF8Encoding]::new($false))
    Write-Host ''
    Write-Host 'VALIDATION PASSED'
    Write-Host "Report: $reportPath"
    Write-Host "EXE SHA-256: $($report.exe.sha256)"
    Write-Host "ZIP SHA-256: $($report.zip.sha256)"
    Write-Host 'Legacy cleanup was not performed. Return this success block to Codex for GitHub publication.'
} finally {
    $env:RCLONE_CONFIG = $originalConfig
    Pop-Location
}
