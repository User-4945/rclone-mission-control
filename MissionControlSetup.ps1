[CmdletBinding()]
param(
    [string]$SourcePath,

    [string]$PreferredRcloneRoot = "C:\Rclone",

    [string]$ApplicationDirectory,

    [switch]$Automation,

    [switch]$UiSmokeTest,

    [string]$RcloneInstallPath,

    [string]$SelectionsPath,

    [string]$StartMenuProgramsPath,

    [string]$StartupDirectory = [Environment]::GetFolderPath("Startup"),

    [switch]$CreateStartMenuShortcut,

    [switch]$RegisterStartup,

    [switch]$KeepSavedMappings
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not $PSBoundParameters.ContainsKey("SourcePath")) {
    $SourcePath = $PSScriptRoot
}
if ([string]::IsNullOrWhiteSpace($SourcePath)) {
    throw "Invalid Mission Control source directory: SourcePath must not be empty."
}
try {
    $script:SourceRoot = [System.IO.Path]::GetFullPath($SourcePath)
}
catch {
    throw "Invalid Mission Control source directory '$SourcePath': $($_.Exception.Message)"
}
if (-not (Test-Path -LiteralPath $script:SourceRoot -PathType Container)) {
    throw "Invalid Mission Control source directory '$script:SourceRoot': directory does not exist."
}

$script:CommonScript = Join-Path $script:SourceRoot "rclone-common.ps1"
if (-not (Test-Path -LiteralPath $script:CommonScript -PathType Leaf)) {
    throw "Mission Control helper module was not found: $script:CommonScript"
}
. $script:CommonScript

function Get-ValidatedRcloneExecutable {
    param([Parameter(Mandatory)][string]$InstallPath)

    $root = [System.IO.Path]::GetFullPath($InstallPath)
    $executable = Join-Path $root "rclone.exe"
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
        throw "No rclone.exe was found in '$root'. Choose the folder containing the existing executable."
    }

    $versionResult = Invoke-RcloneTextCommand -RcloneExecutable $executable -Arguments @("version")
    $versionText = @($versionResult.Output | ForEach-Object { $_.ToString() }) -join "`n"
    if ($versionResult.ExitCode -ne 0 -or $versionText -notmatch "(?im)^rclone\s+v?\d+\.\d+") {
        throw "The executable at '$executable' did not pass Rclone version validation."
    }
    return $executable
}

function Get-DefaultRcloneInstallPath {
    param([Parameter(Mandatory)][string]$PreferredPath)

    try {
        $null = Get-ValidatedRcloneExecutable -InstallPath $PreferredPath
        return [System.IO.Path]::GetFullPath($PreferredPath)
    }
    catch {
        if (-not [string]::Equals($PreferredPath, "C:\Rclone", [StringComparison]::OrdinalIgnoreCase)) {
            return $null
        }
    }

    $candidate = Get-Command "rclone.exe" -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($candidate) {
        $directory = Split-Path -Parent $candidate.Source
        try {
            $null = Get-ValidatedRcloneExecutable -InstallPath $directory
            return $directory
        }
        catch { }
    }

    $folders = @(Get-ChildItem -LiteralPath $PreferredPath -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName "rclone.exe") -PathType Leaf })
    if ($folders.Count -eq 1) {
        try {
            $null = Get-ValidatedRcloneExecutable -InstallPath $folders[0].FullName
            return $folders[0].FullName
        }
        catch { }
    }
    return $null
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

function Read-MissionControlMountConfiguration {
    param([Parameter(Mandatory)][string]$InstallPath)

    $mountsPath = Join-Path $InstallPath "mounts.json"
    if (-not (Test-Path -LiteralPath $mountsPath -PathType Leaf)) {
        return [pscustomobject]@{
            Path = $mountsPath
            Configuration = [pscustomobject]@{ mounts = @() }
            Mappings = @()
        }
    }

    try {
        $configuration = Get-Content -LiteralPath $mountsPath -Raw -Encoding UTF8 |
            ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Could not read mounts.json: $($_.Exception.Message)"
    }
    $mountsProperty = $configuration.PSObject.Properties["mounts"]
    if (-not $mountsProperty -or $mountsProperty.Value -isnot [System.Array]) {
        throw "mounts.json must contain a mounts array."
    }

    $byRemote = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $byDrive = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($mapping in @($mountsProperty.Value)) {
        $remoteName = [string](Get-ObjectPropertyValue -InputObject $mapping -Name "remote")
        $drive = ([string](Get-ObjectPropertyValue -InputObject $mapping -Name "drive")).Trim()
        if ([string]::IsNullOrWhiteSpace($remoteName) -or $drive -notmatch "^[A-Za-z]:?$") {
            throw "mounts.json contains an incomplete or invalid mapping."
        }
        $drive = $drive.TrimEnd(":").ToUpperInvariant() + ":"
        if (-not $byRemote.Add($remoteName)) {
            throw "mounts.json contains more than one mapping for '$remoteName'."
        }
        if (-not $byDrive.Add($drive)) {
            throw "Drive $drive is assigned to more than one remote in mounts.json."
        }
    }

    return [pscustomobject]@{
        Path = $mountsPath
        Configuration = $configuration
        Mappings = @($mountsProperty.Value)
    }
}

function Get-SetupSelectionMap {
    param([Parameter(Mandatory)][object]$Selections)

    $selectionMap = [System.Collections.Generic.Dictionary[string, object]]::new(
        [System.StringComparer]::Ordinal
    )
    if ($Selections -is [System.Collections.IDictionary]) {
        foreach ($key in $Selections.Keys) {
            $selectionMap[[string]$key] = $Selections[$key]
        }
    }
    else {
        foreach ($property in $Selections.PSObject.Properties) {
            $selectionMap[$property.Name] = $property.Value
        }
    }
    return $selectionMap
}

function Initialize-MissionControlShellLinkSupport {
    if ("MissionControl.ShellLink" -as [type]) {
        return
    }

    $typeDefinition = @'
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace MissionControl
{
    [ComImport]
    [Guid("000214F9-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellLinkW
    {
        [PreserveSig] int GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int maxPath, IntPtr findData, uint flags);
        [PreserveSig] int GetIDList(out IntPtr itemIdList);
        [PreserveSig] int SetIDList(IntPtr itemIdList);
        [PreserveSig] int GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder description, int maxPath);
        [PreserveSig] int SetDescription([MarshalAs(UnmanagedType.LPWStr)] string description);
        [PreserveSig] int GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder directory, int maxPath);
        [PreserveSig] int SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string directory);
        [PreserveSig] int GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder arguments, int maxPath);
        [PreserveSig] int SetArguments([MarshalAs(UnmanagedType.LPWStr)] string arguments);
        [PreserveSig] int GetHotkey(out short hotkey);
        [PreserveSig] int SetHotkey(short hotkey);
        [PreserveSig] int GetShowCmd(out int showCommand);
        [PreserveSig] int SetShowCmd(int showCommand);
        [PreserveSig] int GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder iconPath, int maxPath, out int iconIndex);
        [PreserveSig] int SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string iconPath, int iconIndex);
        [PreserveSig] int SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
        [PreserveSig] int Resolve(IntPtr windowHandle, uint flags);
        [PreserveSig] int SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
    }

    [ComImport]
    [Guid("0000010B-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistFile
    {
        [PreserveSig] int GetClassID(out Guid classId);
        [PreserveSig] int IsDirty();
        [PreserveSig] int Load([MarshalAs(UnmanagedType.LPWStr)] string fileName, uint mode);
        [PreserveSig] int Save([MarshalAs(UnmanagedType.LPWStr)] string fileName, [MarshalAs(UnmanagedType.Bool)] bool remember);
        [PreserveSig] int SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string fileName);
        [PreserveSig] int GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string fileName);
    }

    public static class ShellLink
    {
        static readonly Guid ShellLinkClassId = new Guid("00021401-0000-0000-C000-000000000046");

        public static void Create(string targetPath, string workingDirectory, string description, string iconPath, string linkPath)
        {
            object instance = Activator.CreateInstance(Type.GetTypeFromCLSID(ShellLinkClassId));
            try
            {
                IShellLinkW link = (IShellLinkW)instance;
                Marshal.ThrowExceptionForHR(link.SetPath(targetPath));
                Marshal.ThrowExceptionForHR(link.SetWorkingDirectory(workingDirectory));
                Marshal.ThrowExceptionForHR(link.SetDescription(description));
                Marshal.ThrowExceptionForHR(link.SetIconLocation(iconPath, 0));
                Marshal.ThrowExceptionForHR(link.SetShowCmd(1));
                IPersistFile persistFile = (IPersistFile)instance;
                Marshal.ThrowExceptionForHR(persistFile.Save(linkPath, true));
            }
            finally
            {
                Marshal.FinalReleaseComObject(instance);
            }
        }

        public static string[] Read(string linkPath)
        {
            object instance = Activator.CreateInstance(Type.GetTypeFromCLSID(ShellLinkClassId));
            try
            {
                IPersistFile persistFile = (IPersistFile)instance;
                Marshal.ThrowExceptionForHR(persistFile.Load(linkPath, 0));
                IShellLinkW link = (IShellLinkW)instance;
                StringBuilder target = new StringBuilder(32768);
                StringBuilder workingDirectory = new StringBuilder(32768);
                StringBuilder iconPath = new StringBuilder(32768);
                int iconIndex;
                Marshal.ThrowExceptionForHR(link.GetPath(target, target.Capacity, IntPtr.Zero, 0));
                Marshal.ThrowExceptionForHR(link.GetWorkingDirectory(workingDirectory, workingDirectory.Capacity));
                Marshal.ThrowExceptionForHR(link.GetIconLocation(iconPath, iconPath.Capacity, out iconIndex));
                return new[] { target.ToString(), workingDirectory.ToString(), iconPath.ToString() };
            }
            finally
            {
                Marshal.FinalReleaseComObject(instance);
            }
        }
    }
}
'@
    Add-Type -TypeDefinition $typeDefinition -Language CSharp -ErrorAction Stop
}

function Invoke-MissionControlSetupApply {
    param(
        [Parameter(Mandatory)][string]$InstallPath,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$DisplayedRemoteNames,
        [Parameter(Mandatory)][object]$Selections,
        [Parameter(Mandatory)][object]$AutoMountSelections,
        [bool]$CreateShortcut,
        [bool]$ConfigureStartup,
        [bool]$StartAtSignIn,
        [string]$StartupDirectory,
        [switch]$PreserveMappings,
        [string]$ProgramsPath
    )

    $root = [System.IO.Path]::GetFullPath($InstallPath)
    $null = Get-ValidatedRcloneExecutable -InstallPath $root
    $installer = Join-Path $script:SourceRoot "Install-MissionControl.ps1"
    if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
        throw "Mission Control installer was not found: $installer"
    }

    $appRoot = if ($ApplicationDirectory) { $ApplicationDirectory } elseif ($Automation) { $root } else {
        Join-Path ([Environment]::GetFolderPath("LocalApplicationData")) "Programs\Rclone Mission Control"
    }
    $options = @{}
    if ($appRoot -ne $root) { $options.ApplicationDirectory = $appRoot; $options.ImportLegacySettings = [bool]$PreserveMappings }
    & $installer -RcloneInstallPath $root -SourcePath $script:SourceRoot -Force @options

    $rcloneExecutable = Get-ValidatedRcloneExecutable -InstallPath $root
    $root = $appRoot
    $currentRemotes = @(Get-ConfiguredRemotes -RcloneExecutable $rcloneExecutable)
    $currentNames = @($currentRemotes | ForEach-Object { [string]$_.Name })
    $shownNames = @($DisplayedRemoteNames)
    if ($currentNames.Count -ne $shownNames.Count -or
        @($currentNames | Where-Object { $_ -cnotin $shownNames }).Count -gt 0 -or
        @($shownNames | Where-Object { $_ -cnotin $currentNames }).Count -gt 0) {
        throw "The remote inventory changed. Refresh remotes and review the drive choices before applying."
    }

    if ($PreserveMappings) {
        $mountCount = @((Read-MissionControlMountConfiguration -InstallPath $root).Mappings).Count
    }
    else {
        $selectionMap = Get-SetupSelectionMap -Selections $Selections
        $autoMountMap = Get-SetupSelectionMap -Selections $AutoMountSelections
        if ($selectionMap.Count -ne $currentNames.Count) {
            throw "Drive choices do not match the current remote inventory."
        }
        if ($autoMountMap.Count -ne $currentNames.Count) {
            throw "AutoMount choices do not match the current remote inventory."
        }
        foreach ($name in $currentNames) {
            if (-not $selectionMap.ContainsKey($name)) {
                throw "No drive choice was provided for remote '$name'."
            }
            if (-not $autoMountMap.ContainsKey($name) -or $autoMountMap[$name] -isnot [bool]) {
                throw "No valid AutoMount choice was provided for remote '$name'."
            }
        }
        foreach ($name in @($selectionMap.Keys)) {
            if ($name -cnotin $currentNames) {
                throw "The selected remote '$name' is no longer configured."
            }
        }

        $mountConfiguration = Read-MissionControlMountConfiguration -InstallPath $root
        $existingByRemote = [System.Collections.Generic.Dictionary[string, object]]::new(
            [System.StringComparer]::Ordinal
        )
        foreach ($mapping in $mountConfiguration.Mappings) {
            $name = [string](Get-ObjectPropertyValue -InputObject $mapping -Name "remote")
            $drive = ([string](Get-ObjectPropertyValue -InputObject $mapping -Name "drive")).Trim()
            $existingByRemote.Add($name, [pscustomobject]@{
                Mapping = $mapping
                Drive = $drive.TrimEnd(":").ToUpperInvariant() + ":"
            })
        }

        $remoteSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($name in $currentNames) {
            [void]$remoteSet.Add($name)
        }
        $claimedDrives = [System.Collections.Generic.Dictionary[string, string]]::new(
            [System.StringComparer]::OrdinalIgnoreCase
        )
        foreach ($mapping in $mountConfiguration.Mappings) {
            $name = [string](Get-ObjectPropertyValue -InputObject $mapping -Name "remote")
            if ($remoteSet.Contains($name)) {
                continue
            }
            $drive = ([string](Get-ObjectPropertyValue -InputObject $mapping -Name "drive")).Trim()
            $drive = $drive.TrimEnd(":").ToUpperInvariant() + ":"
            $claimedDrives.Add($drive, $name)
        }

        $updatedMappings = [System.Collections.Generic.List[object]]::new()
        foreach ($mapping in $mountConfiguration.Mappings) {
            $name = [string](Get-ObjectPropertyValue -InputObject $mapping -Name "remote")
            if (-not $remoteSet.Contains($name)) {
                $updatedMappings.Add($mapping)
            }
        }

        foreach ($name in $currentNames) {
            $requestedDrive = ([string]$selectionMap[$name]).Trim()
            if ([string]::IsNullOrWhiteSpace($requestedDrive) -or
                $requestedDrive -eq "Monitoring only") {
                continue
            }
            if ($requestedDrive -notmatch "^[A-Za-z]:?$") {
                throw "Remote '$name' has an invalid drive choice: '$requestedDrive'."
            }
            $drive = $requestedDrive.TrimEnd(":").ToUpperInvariant() + ":"
            if ($claimedDrives.ContainsKey($drive)) {
                throw "Drive $drive is already assigned to '$($claimedDrives[$drive])'."
            }

            $sameSavedMapping = $existingByRemote.ContainsKey($name) -and
                $existingByRemote[$name].Drive -eq $drive
            if ($sameSavedMapping) {
                Assert-WindowsDriveLetterAvailable -Drive $drive -IgnoreManagedDrive $drive
            }
            else {
                Assert-WindowsDriveLetterAvailable -Drive $drive
            }
            $claimedDrives.Add($drive, $name)

            if ($existingByRemote.ContainsKey($name)) {
                $mappingEntry = ConvertTo-SetupOrderedMap -InputObject $existingByRemote[$name].Mapping
                $mappingEntry["drive"] = $drive
                $mappingEntry["autoMount"] = [bool]$autoMountMap[$name]
            }
            else {
                $mappingEntry = [ordered]@{
                    remote = $name
                    drive = $drive
                    autoMount = [bool]$autoMountMap[$name]
                }
            }
            $updatedMappings.Add($mappingEntry)
        }

        $newConfiguration = ConvertTo-SetupOrderedMap -InputObject $mountConfiguration.Configuration
        $newConfiguration["mounts"] = $updatedMappings.ToArray()
        Write-AtomicJsonFile -Path $mountConfiguration.Path -Value $newConfiguration -Depth 10
        $mountCount = $updatedMappings.Count
    }

    $configuredMounts = Get-ConfiguredMounts -ProjectRoot $root -Remotes $currentRemotes
    $autoMountCount = @($configuredMounts.Values | Where-Object { $_.AutoMount }).Count
    $startupRegistered = $false
    if ($ConfigureStartup) {
        $startupScript = Join-Path $root "Set-MissionControlStartup.ps1"
        if (-not (Test-Path -LiteralPath $startupScript -PathType Leaf)) {
            throw "The installed startup configuration script was not found: $startupScript"
        }
        if ($StartAtSignIn -or $autoMountCount -gt 0) {
            & $startupScript -Action Enable -LaunchDesktop:$StartAtSignIn `
                -MountDrives:($autoMountCount -gt 0) -StartupDirectory $StartupDirectory -Confirm:$false
            $startupRegistered = $true
        }
        else {
            & $startupScript -Action Disable -StartupDirectory $StartupDirectory -Confirm:$false
        }
    }

    $shortcutPath = $null
    if ($CreateShortcut) {
        if ([string]::IsNullOrWhiteSpace($ProgramsPath)) {
            $ProgramsPath = [Environment]::GetFolderPath([Environment+SpecialFolder]::Programs)
        }
        if ([string]::IsNullOrWhiteSpace($ProgramsPath)) {
            throw "The current user's Start Menu Programs folder could not be resolved."
        }
        $ProgramsPath = [System.IO.Path]::GetFullPath($ProgramsPath)
        if (-not (Test-Path -LiteralPath $ProgramsPath -PathType Container)) {
            New-Item -Path $ProgramsPath -ItemType Directory -Force | Out-Null
        }
        $shortcutPath = Join-Path $ProgramsPath "Rclone Mission Control.lnk"
        $launcherPath = Join-Path $root "MissionControl.Desktop.exe"
        if (-not (Test-Path -LiteralPath $launcherPath -PathType Leaf)) {
            throw "The installed desktop application was not found: $launcherPath"
        }
        $iconPath = Join-Path $root "mission-control.ico"
        if (-not (Test-Path -LiteralPath $iconPath -PathType Leaf)) {
            throw "The Mission Control application icon was not found: $iconPath"
        }
        Initialize-MissionControlShellLinkSupport
        [MissionControl.ShellLink]::Create(
            $launcherPath,
            $root,
            "Open the Rclone Mission Control desktop app.",
            $iconPath,
            $shortcutPath
        )
    }

    return [pscustomobject]@{
        InstallPath = $root
        RcloneExecutable = $rcloneExecutable
        RemoteCount = $currentNames.Count
        MountCount = $mountCount
        AutoMountCount = $autoMountCount
        ShortcutPath = $shortcutPath
        StartupRegistered = $startupRegistered
    }
}

if ($Automation) {
    if ([string]::IsNullOrWhiteSpace($RcloneInstallPath) -or
        [string]::IsNullOrWhiteSpace($SelectionsPath)) {
        throw "Automation mode requires -RcloneInstallPath and -SelectionsPath."
    }
    $selections = Get-Content -LiteralPath $SelectionsPath -Raw -Encoding UTF8 |
        ConvertFrom-Json -ErrorAction Stop
    $rclone = Get-ValidatedRcloneExecutable -InstallPath $RcloneInstallPath
    $remotes = @(Get-ConfiguredRemotes -RcloneExecutable $rclone)
    $automationAutoMount = [ordered]@{}
    foreach ($remote in $remotes) {
        $automationAutoMount[[string]$remote.Name] = $false
    }
    $result = Invoke-MissionControlSetupApply `
        -InstallPath $RcloneInstallPath `
        -DisplayedRemoteNames @($remotes | ForEach-Object { [string]$_.Name }) `
        -Selections $selections `
        -AutoMountSelections $automationAutoMount `
        -PreserveMappings:$KeepSavedMappings `
        -CreateShortcut ([bool]$CreateStartMenuShortcut) `
        -ConfigureStartup:$RegisterStartup `
        -StartAtSignIn:$RegisterStartup `
        -StartupDirectory $StartupDirectory `
        -ProgramsPath $StartMenuProgramsPath
    $result | Add-Member -NotePropertyName DefaultPreselectedPath `
        -NotePropertyValue (Get-DefaultRcloneInstallPath -PreferredPath $PreferredRcloneRoot)
    $result | ConvertTo-Json -Compress
    return
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:SetupForm = New-Object System.Windows.Forms.Form
$script:SetupForm.Text = "Rclone Mission Control Setup"
$script:SetupForm.Icon = [System.Drawing.Icon]::new((Join-Path $script:SourceRoot "mission-control.ico"))
$script:SetupForm.StartPosition = "CenterScreen"
$script:SetupForm.MinimumSize = New-Object System.Drawing.Size(760, 650)
$script:SetupForm.Size = New-Object System.Drawing.Size(900, 760)
$script:SetupForm.Font = New-Object System.Drawing.Font("Segoe UI", 9)
$script:SetupForm.BackColor = [System.Drawing.Color]::FromArgb(16, 25, 43)
$script:SetupForm.ForeColor = [System.Drawing.Color]::FromArgb(232, 239, 251)

$title = New-Object System.Windows.Forms.Label
$title.Text = "Install or update Rclone Mission Control"
$title.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 18)
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(24, 18)
$script:SetupForm.Controls.Add($title)

$pathLabel = New-Object System.Windows.Forms.Label
$pathLabel.Text = "1. Choose your existing rclone installation"
$pathLabel.AutoSize = $true
$pathLabel.Location = New-Object System.Drawing.Point(26, 70)
$script:SetupForm.Controls.Add($pathLabel)

$script:PathBox = New-Object System.Windows.Forms.TextBox
$script:PathBox.Name = "RcloneInstallPath"
$script:PathBox.ReadOnly = $true
$script:PathBox.Anchor = "Top,Left,Right"
$script:PathBox.Location = New-Object System.Drawing.Point(26, 94)
$script:PathBox.Size = New-Object System.Drawing.Size(650, 28)
$script:SetupForm.Controls.Add($script:PathBox)

$browseButton = New-Object System.Windows.Forms.Button
$browseButton.Name = "BrowseRcloneFolder"
$browseButton.Text = "Browse..."
$browseButton.Anchor = "Top,Right"
$browseButton.Location = New-Object System.Drawing.Point(690, 92)
$browseButton.Size = New-Object System.Drawing.Size(165, 32)
$script:SetupForm.Controls.Add($browseButton)

$openConfigButton = New-Object System.Windows.Forms.Button
$openConfigButton.Name = "OpenRcloneConfig"
$openConfigButton.Text = "Open rclone config"
$openConfigButton.Location = New-Object System.Drawing.Point(26, 138)
$openConfigButton.Size = New-Object System.Drawing.Size(165, 34)
$openConfigButton.Enabled = $false
$script:SetupForm.Controls.Add($openConfigButton)

$refreshButton = New-Object System.Windows.Forms.Button
$refreshButton.Name = "RefreshRemotes"
$refreshButton.Text = "Refresh remotes"
$refreshButton.Location = New-Object System.Drawing.Point(201, 138)
$refreshButton.Size = New-Object System.Drawing.Size(165, 34)
$refreshButton.Enabled = $false
$script:SetupForm.Controls.Add($refreshButton)

$script:RemoteStatus = New-Object System.Windows.Forms.Label
$script:RemoteStatus.AutoSize = $true
$script:RemoteStatus.Location = New-Object System.Drawing.Point(26, 207)
$script:RemoteStatus.Text = "Select the folder containing rclone.exe."
$script:SetupForm.Controls.Add($script:RemoteStatus)

$script:DesktopPrerequisites = New-Object System.Windows.Forms.LinkLabel
$script:DesktopPrerequisites.Name = "DesktopPrerequisites"
$script:DesktopPrerequisites.Location = New-Object System.Drawing.Point(26, 182)
$script:DesktopPrerequisites.Size = New-Object System.Drawing.Size(829, 20)
$script:DesktopPrerequisites.LinkColor = [System.Drawing.Color]::FromArgb(125, 202, 255)
$script:DesktopPrerequisites.ActiveLinkColor = [System.Drawing.Color]::FromArgb(164, 220, 255)
$script:DesktopPrerequisites.VisitedLinkColor = $script:DesktopPrerequisites.LinkColor
$script:SetupForm.Controls.Add($script:DesktopPrerequisites)
$script:DesktopRuntimeStatus = Get-MissionControlDesktopRuntimeStatus
if ($script:DesktopRuntimeStatus.Ready) {
    $script:DesktopPrerequisites.Text = "Desktop prerequisites detected: .NET 10 Desktop Runtime and WebView2 Evergreen."
    $script:DesktopPrerequisites.LinkArea = New-Object System.Windows.Forms.LinkArea(0, 0)
}
else {
    $script:DesktopPrerequisites.ForeColor = [System.Drawing.Color]::Salmon
    $script:DesktopPrerequisites.Text = "Desktop requirements missing: $($script:DesktopRuntimeStatus.Missing -join ', '). Get runtime downloads."
    $linkStart = $script:DesktopPrerequisites.Text.IndexOf("Get runtime downloads.", [System.StringComparison]::Ordinal)
    $runtimeLink = $script:DesktopPrerequisites.Links.Add($linkStart, "Get runtime downloads.".Length)
    $runtimeLink.LinkData = "https://dotnet.microsoft.com/download/dotnet/10.0"
    $runtimeLink.Description = "Install .NET 10 Desktop Runtime and WebView2 Evergreen."
    $script:DesktopPrerequisites.add_LinkClicked({
        if ($script:DesktopRuntimeStatus.Missing -contains ".NET 10 Desktop Runtime (x64)") {
            Start-Process -FilePath $script:DesktopRuntimeStatus.DotNetDownload
        }
        if ($script:DesktopRuntimeStatus.Missing -contains "Microsoft Edge WebView2 Evergreen Runtime") {
            Start-Process -FilePath $script:DesktopRuntimeStatus.WebViewDownload
        }
    })
}

$script:RemoteGrid = New-Object System.Windows.Forms.DataGridView
$script:RemoteGrid.Name = "RemoteMappings"
$script:RemoteGrid.Location = New-Object System.Drawing.Point(26, 231)
$script:RemoteGrid.Size = New-Object System.Drawing.Size(829, 300)
$script:RemoteGrid.Anchor = "Top,Bottom,Left,Right"
$script:RemoteGrid.AllowUserToAddRows = $false
$script:RemoteGrid.AllowUserToDeleteRows = $false
$script:RemoteGrid.AllowUserToResizeRows = $false
$script:RemoteGrid.AutoSizeColumnsMode = "Fill"
$script:RemoteGrid.BackgroundColor = [System.Drawing.Color]::FromArgb(23, 35, 57)
$script:RemoteGrid.BorderStyle = "None"
$script:RemoteGrid.RowHeadersVisible = $false
$script:RemoteGrid.SelectionMode = "CellSelect"
$script:RemoteGrid.MultiSelect = $false
$script:RemoteGrid.EnableHeadersVisualStyles = $false
$script:RemoteGrid.ColumnHeadersDefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(36, 52, 80)
$script:RemoteGrid.ColumnHeadersDefaultCellStyle.ForeColor = $script:SetupForm.ForeColor
$script:RemoteGrid.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(23, 35, 57)
$script:RemoteGrid.DefaultCellStyle.ForeColor = $script:SetupForm.ForeColor
$script:RemoteGrid.DefaultCellStyle.SelectionBackColor = [System.Drawing.Color]::FromArgb(46, 68, 103)
$script:RemoteGrid.DefaultCellStyle.SelectionForeColor = $script:SetupForm.ForeColor
$script:RemoteGrid.GridColor = [System.Drawing.Color]::FromArgb(49, 65, 92)
$script:RemoteGrid.Columns.Add("remote", "Configured remote") | Out-Null
$driveColumn = New-Object System.Windows.Forms.DataGridViewComboBoxColumn
$driveColumn.Name = "drive"
$driveColumn.HeaderText = "Windows drive mapping"
$driveColumn.FlatStyle = "Flat"
$script:RemoteGrid.Columns.Add($driveColumn) | Out-Null
$autoMountColumn = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn
$autoMountColumn.Name = "autoMount"
$autoMountColumn.HeaderText = "Mount at sign-in"
$autoMountColumn.ThreeState = $false
$script:RemoteGrid.Columns.Add($autoMountColumn) | Out-Null
$script:RemoteGrid.Columns["remote"].ReadOnly = $true
$script:RemoteGrid.Columns["remote"].FillWeight = 48
$script:RemoteGrid.Columns["drive"].FillWeight = 34
$script:RemoteGrid.Columns["autoMount"].FillWeight = 18
$script:SetupForm.Controls.Add($script:RemoteGrid)

$mappingHint = New-Object System.Windows.Forms.Label
$mappingHint.Text = "2. Choose a drive letter or Monitoring only for each remote. Mount at sign-in is optional. Editing a row automatically switches from preserving saved mappings to applying these choices."
$mappingHint.AutoSize = $false
$mappingHint.Anchor = "Bottom,Left,Right"
$mappingHint.Location = New-Object System.Drawing.Point(26, 540)
$mappingHint.Size = New-Object System.Drawing.Size(829, 36)
$script:SetupForm.Controls.Add($mappingHint)

$script:ShortcutCheck = New-Object System.Windows.Forms.CheckBox
$script:ShortcutCheck.Name = "CreateStartMenuShortcut"
$script:ShortcutCheck.Text = "Create Start menu shortcut"
$script:ShortcutCheck.Checked = $true
$script:ShortcutCheck.AutoSize = $true
$script:ShortcutCheck.Anchor = "Bottom,Left"
$script:ShortcutCheck.Location = New-Object System.Drawing.Point(26, 612)
$script:SetupForm.Controls.Add($script:ShortcutCheck)

$preserveMappings = New-Object System.Windows.Forms.CheckBox
$preserveMappings.Text = "Keep saved drive mappings (recommended for updates)"
$preserveMappings.Checked = $false
$preserveMappings.AutoSize = $true
$preserveMappings.Anchor = "Bottom,Left"
$preserveMappings.Location = New-Object System.Drawing.Point(26, 582)
$script:SetupForm.Controls.Add($preserveMappings)

$script:StartupCheck = New-Object System.Windows.Forms.CheckBox
$script:StartupCheck.Name = "StartAtSignIn"
$script:StartupCheck.Text = "Start Mission Control when I sign in (adds it to Windows Startup Apps)"
$script:StartupCheck.Checked = $true
$script:StartupCheck.AutoSize = $true
$script:StartupCheck.Anchor = "Bottom,Left"
$script:StartupCheck.Location = New-Object System.Drawing.Point(202, 612)
$script:SetupForm.Controls.Add($script:StartupCheck)

$startupHint = New-Object System.Windows.Forms.Label
$startupHint.Text = "AutoMount is opt-in per remote above. Setup saves preferences; it does not mount or disconnect drives now."
$startupHint.AutoSize = $false
$startupHint.Anchor = "Bottom,Left,Right"
$startupHint.Location = New-Object System.Drawing.Point(26, 642)
$startupHint.Size = New-Object System.Drawing.Size(829, 24)
$script:SetupForm.Controls.Add($startupHint)
$script:ApplyButton = New-Object System.Windows.Forms.Button
$script:ApplyButton.Name = "InstallAndApply"
$script:ApplyButton.Text = "Install Mission Control"
$script:ApplyButton.Enabled = $false
$script:ApplyButton.Anchor = "Bottom,Right"
$script:ApplyButton.Location = New-Object System.Drawing.Point(645, 670)
$script:ApplyButton.Size = New-Object System.Drawing.Size(210, 38)
$script:SetupForm.Controls.Add($script:ApplyButton)

$cancelButton = New-Object System.Windows.Forms.Button
$cancelButton.Text = "Cancel"
$cancelButton.Anchor = "Bottom,Right"
$cancelButton.Location = New-Object System.Drawing.Point(540, 670)
$cancelButton.Size = New-Object System.Drawing.Size(95, 38)
$cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
$script:SetupForm.Controls.Add($cancelButton)
$script:SetupForm.CancelButton = $cancelButton

$script:CurrentInstallPath = $null
$script:RemoteDefinitions = @()
$script:SavedMappings = [System.Collections.Generic.Dictionary[string, object]]::new(
    [System.StringComparer]::Ordinal
)
$script:UpdatingGrid = $false
$script:InventoryLoaded = $false

function Get-GridSelections {
    $selections = [System.Collections.Generic.Dictionary[string, string]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($row in $script:RemoteGrid.Rows) {
        $name = [string]$row.Cells["remote"].Value
        $value = [string]$row.Cells["drive"].Value
        if ($name) {
            $selections[$name] = if ([string]::IsNullOrWhiteSpace($value)) { "Monitoring only" } else { $value }
        }
    }
    return $selections
}

function Get-GridAutoMountSelections {
    $selections = [System.Collections.Generic.Dictionary[string, bool]]::new(
        [System.StringComparer]::Ordinal
    )
    foreach ($row in $script:RemoteGrid.Rows) {
        $name = [string]$row.Cells["remote"].Value
        if ($name) {
            $selections[$name] = [bool]$row.Cells["autoMount"].Value
        }
    }
    return $selections
}

function Set-RemoteGridRows {
    param([System.Collections.IDictionary]$PreserveSelections)

    $script:UpdatingGrid = $true
    try {
        $script:RemoteGrid.Rows.Clear()
        foreach ($remote in $script:RemoteDefinitions) {
            $rowIndex = $script:RemoteGrid.Rows.Add()
            $row = $script:RemoteGrid.Rows[$rowIndex]
            $row.Cells["remote"].Value = [string]$remote.Name
            $savedValue = "Monitoring only"
            if ($PreserveSelections -and $PreserveSelections.ContainsKey([string]$remote.Name)) {
                $savedValue = [string]$PreserveSelections[[string]$remote.Name]
            }
            elseif ($script:SavedMappings.ContainsKey([string]$remote.Name)) {
                $savedValue = [string]$script:SavedMappings[[string]$remote.Name].Drive
            }
            $cell = [System.Windows.Forms.DataGridViewComboBoxCell]$row.Cells["drive"]
            $cell.Items.Add("Monitoring only") | Out-Null
            if ($savedValue -ne "Monitoring only") {
                $cell.Items.Add($savedValue) | Out-Null
            }
            $cell.Value = $savedValue
            $row.Cells["autoMount"].Value = [bool](
                $script:SavedMappings.ContainsKey([string]$remote.Name) -and
                $script:SavedMappings[[string]$remote.Name].AutoMount -and
                $savedValue -ne "Monitoring only"
            )
        }
    }
    finally {
        $script:UpdatingGrid = $false
    }
    Update-RemoteGridChoices
    $script:ApplyButton.Enabled = $script:InventoryLoaded
}

function Update-RemoteGridChoices {
    if ($script:UpdatingGrid -or $script:RemoteGrid.Rows.Count -eq 0) {
        return
    }
    $script:UpdatingGrid = $true
    try {
        $inventory = Get-WindowsDriveLetterInventory
        $selections = Get-GridSelections
        $knownNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($remote in $script:RemoteDefinitions) {
            [void]$knownNames.Add([string]$remote.Name)
        }

        foreach ($row in $script:RemoteGrid.Rows) {
            $name = [string]$row.Cells["remote"].Value
            $selected = [string]$row.Cells["drive"].Value
            if ([string]::IsNullOrWhiteSpace($selected)) {
                $selected = "Monitoring only"
            }
            $reserved = [System.Collections.Generic.HashSet[string]]::new(
                [System.StringComparer]::OrdinalIgnoreCase
            )
            foreach ($mappingName in $script:SavedMappings.Keys) {
                if (-not $knownNames.Contains($mappingName)) {
                    [void]$reserved.Add([string]$script:SavedMappings[$mappingName].Drive)
                }
            }
            foreach ($otherName in $selections.Keys) {
                if ($otherName -ne $name -and $selections[$otherName] -match "^[A-Za-z]:?$") {
                    [void]$reserved.Add($selections[$otherName].TrimEnd(":").ToUpperInvariant() + ":")
                }
            }

            $cell = [System.Windows.Forms.DataGridViewComboBoxCell]$row.Cells["drive"]
            $cell.Items.Clear()
            $cell.Items.Add("Monitoring only") | Out-Null
            foreach ($codePoint in 67..90) {
                $drive = "$([char]$codePoint):"
                $isOwnSavedDrive = $script:SavedMappings.ContainsKey($name) -and
                    $script:SavedMappings[$name].Drive -eq $drive -and $selected -eq $drive
                if ($reserved.Contains($drive)) {
                    continue
                }
                if ($inventory.ContainsKey($drive) -and -not $isOwnSavedDrive) {
                    continue
                }
                $cell.Items.Add($drive) | Out-Null
            }
            if ($selected -ne "Monitoring only" -and -not $cell.Items.Contains($selected)) {
                $cell.Items.Add($selected) | Out-Null
            }
            $cell.Value = $selected
        }
    }
    finally {
        $script:UpdatingGrid = $false
    }
}

function Read-SelectedRootMappings {
    $script:SavedMappings.Clear()
    $configurationRoot = if ($ApplicationDirectory -and
        (Test-Path -LiteralPath (Join-Path $ApplicationDirectory "mounts.json") -PathType Leaf)) {
        [System.IO.Path]::GetFullPath($ApplicationDirectory)
    }
    else {
        $script:CurrentInstallPath
    }
    $configuration = Read-MissionControlMountConfiguration -InstallPath $configurationRoot
    foreach ($mapping in $configuration.Mappings) {
        $name = [string](Get-ObjectPropertyValue -InputObject $mapping -Name "remote")
        $drive = ([string](Get-ObjectPropertyValue -InputObject $mapping -Name "drive")).Trim()
        $script:SavedMappings.Add($name, [pscustomobject]@{
            Mapping = $mapping
            Drive = $drive.TrimEnd(":").ToUpperInvariant() + ":"
            AutoMount = [bool](Get-ObjectPropertyValue -InputObject $mapping -Name "autoMount" -DefaultValue $false)
        })
    }
    $preserveMappings.Checked = $script:SavedMappings.Count -gt 0
}

function Refresh-RemoteInventory {
    if (-not $script:CurrentInstallPath) {
        return
    }
    $previousSelections = Get-GridSelections
    try {
        $rcloneExecutable = Get-ValidatedRcloneExecutable -InstallPath $script:CurrentInstallPath
        $script:RemoteDefinitions = @(Get-ConfiguredRemotes -RcloneExecutable $rcloneExecutable)
        $script:InventoryLoaded = $true
        Read-SelectedRootMappings
        Set-RemoteGridRows -PreserveSelections $previousSelections
        $script:RemoteStatus.ForeColor = $script:SetupForm.ForeColor
        $script:RemoteStatus.Text = if ($script:RemoteDefinitions.Count -eq 0) {
            "No remotes are configured. Open rclone config to add one, or install for monitoring-only setup."
        }
        else {
            "$($script:RemoteDefinitions.Count) configured remote(s) discovered. Names are shown exactly as Rclone returned them."
        }
    }
    catch {
        $script:InventoryLoaded = $false
        $script:RemoteStatus.ForeColor = [System.Drawing.Color]::Salmon
        if ($script:RemoteDefinitions.Count -gt 0) {
            $script:RemoteStatus.Text = "Discovery refresh failed; showing the last successful inventory. Refresh before applying. $($_.Exception.Message)"
        }
        else {
            $script:RemoteStatus.Text = "Remote discovery failed: $($_.Exception.Message)"
        }
        $script:ApplyButton.Enabled = $false
    }
}

function Set-SelectedRcloneRoot {
    param([Parameter(Mandatory)][string]$InstallPath)

    $fullPath = [System.IO.Path]::GetFullPath($InstallPath)
    $null = Get-ValidatedRcloneExecutable -InstallPath $fullPath
    $script:CurrentInstallPath = $fullPath
    $script:PathBox.Text = $fullPath
    $script:ApplyButton.Text = if (Test-Path -LiteralPath (Join-Path $fullPath "MissionControl.Desktop.exe")) { "Update Mission Control" } else { "Install Mission Control" }
    $script:OpenConfigButton.Enabled = $true
    $script:RefreshButton.Enabled = $true
    $script:ApplyButton.Enabled = $false
    $script:InventoryLoaded = $false
    $script:RemoteDefinitions = @()
    $script:RemoteGrid.Rows.Clear()
    Refresh-RemoteInventory
}

$browseButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = "Choose the folder containing the existing rclone.exe."
    $dialog.ShowNewFolderButton = $false
    if ($script:CurrentInstallPath) {
        $dialog.SelectedPath = $script:CurrentInstallPath
    }
    elseif (Test-Path -LiteralPath "C:\Rclone" -PathType Container) {
        $dialog.SelectedPath = "C:\Rclone"
    }
    if ($dialog.ShowDialog($script:SetupForm) -eq [System.Windows.Forms.DialogResult]::OK) {
        try {
            Set-SelectedRcloneRoot -InstallPath $dialog.SelectedPath
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show(
                $script:SetupForm,
                $_.Exception.Message,
                "Invalid Rclone folder",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
        }
    }
    $dialog.Dispose()
})

$refreshButton.Add_Click({
    Refresh-RemoteInventory
})

$openConfigButton.Add_Click({
    try {
        $rcloneExecutable = Get-ValidatedRcloneExecutable -InstallPath $script:CurrentInstallPath
        $process = Start-Process -FilePath $rcloneExecutable -ArgumentList "config" `
            -WorkingDirectory $script:CurrentInstallPath -Wait -PassThru
        if ($process.ExitCode -ne 0) {
            throw "rclone config exited with code $($process.ExitCode)."
        }
        Refresh-RemoteInventory
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            $script:SetupForm,
            $_.Exception.Message,
            "Rclone configuration",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
})

$script:RemoteGrid.add_CurrentCellDirtyStateChanged({
    if ($script:RemoteGrid.IsCurrentCellDirty) {
        $script:RemoteGrid.CommitEdit([System.Windows.Forms.DataGridViewDataErrorContexts]::Commit)
    }
})

$script:RemoteGrid.add_CellValueChanged({
    $currentCell = $script:RemoteGrid.CurrentCell
    if ($script:UpdatingGrid -or -not $currentCell -or
        $currentCell.ColumnIndex -notin @(
            $script:RemoteGrid.Columns["drive"].Index,
            $script:RemoteGrid.Columns["autoMount"].Index
        )) {
        return
    }
    $preserveMappings.Checked = $false
    if ($currentCell.ColumnIndex -eq $script:RemoteGrid.Columns["autoMount"].Index) {
        $row = $script:RemoteGrid.Rows[$currentCell.RowIndex]
        if ([bool]$row.Cells["autoMount"].Value -and
            [string]$row.Cells["drive"].Value -eq "Monitoring only") {
            $row.Cells["autoMount"].Value = $false
            [System.Windows.Forms.MessageBox]::Show(
                $script:SetupForm,
                "Choose a drive letter before enabling Mount at sign-in.",
                "Drive letter required",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information
            ) | Out-Null
        }
        return
    }
    $changedRow = $script:RemoteGrid.Rows[$currentCell.RowIndex]
    if ([string]$changedRow.Cells["drive"].Value -eq "Monitoring only") {
        $changedRow.Cells["autoMount"].Value = $false
    }
    $selections = Get-GridSelections
    $seen = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )
    foreach ($name in $selections.Keys) {
        $drive = $selections[$name]
        if ($drive -notmatch "^[A-Za-z]:?$") {
            continue
        }
        $normalized = $drive.TrimEnd(":").ToUpperInvariant() + ":"
        if (-not $seen.Add($normalized)) {
            $row = $script:RemoteGrid.Rows[$currentCell.RowIndex]
            $row.Cells["drive"].Value = "Monitoring only"
            [System.Windows.Forms.MessageBox]::Show(
                $script:SetupForm,
                "That drive letter is already selected for another remote.",
                "Drive already selected",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
    }
    Update-RemoteGridChoices
})

$script:ApplyButton.Add_Click({
    try {
        $choices = Get-GridSelections
        $autoMountChoices = Get-GridAutoMountSelections
        $displayedNames = @($script:RemoteDefinitions | ForEach-Object { [string]$_.Name })
        $result = Invoke-MissionControlSetupApply `
            -InstallPath $script:CurrentInstallPath `
            -DisplayedRemoteNames $displayedNames `
            -Selections $choices `
            -AutoMountSelections $autoMountChoices `
            -ProgramsPath $StartMenuProgramsPath `
            -CreateShortcut $script:ShortcutCheck.Checked `
            -ConfigureStartup $true `
            -StartAtSignIn $script:StartupCheck.Checked `
            -StartupDirectory $StartupDirectory `
            -PreserveMappings:$preserveMappings.Checked
        $shortcutMessage = if ($result.ShortcutPath) {
            "Start menu shortcut: $($result.ShortcutPath)"
        }
        else {
            "No Start menu shortcut was created."
        }
        $launch = [System.Windows.Forms.MessageBox]::Show(
            $script:SetupForm,
            "Mission Control is ready. $($result.MountCount) drive mapping(s) configured; $($result.AutoMountCount) opted in to sign-in AutoMount. No mounts were started now.`n`n$shortcutMessage`nStartup Apps registration: $(if ($result.StartupRegistered) { 'Enabled' } else { 'Disabled' })`n`nOpen Mission Control now?",
            "Setup complete",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Information
        )
        if ($launch -eq [System.Windows.Forms.DialogResult]::Yes) {
            Start-Process -FilePath (Join-Path $result.InstallPath "MissionControl.Desktop.exe") -WorkingDirectory $result.InstallPath
        }
        $script:SetupForm.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $script:SetupForm.Close()
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            $script:SetupForm,
            $_.Exception.Message,
            "Setup could not be applied",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
})

$defaultRoot = Get-DefaultRcloneInstallPath -PreferredPath $PreferredRcloneRoot
if ($defaultRoot) {
    try {
        Set-SelectedRcloneRoot -InstallPath $defaultRoot
    }
    catch {
        $script:RemoteStatus.ForeColor = [System.Drawing.Color]::Salmon
        $script:RemoteStatus.Text = "The default Rclone executable could not be opened. Browse to another installation."
    }
}
else {
    $preferredExecutable = Join-Path $PreferredRcloneRoot "rclone.exe"
    if (Test-Path -LiteralPath $preferredExecutable -PathType Leaf) {
        try {
            $null = Get-ValidatedRcloneExecutable -InstallPath $PreferredRcloneRoot
            $script:RemoteStatus.Text = "The preferred Rclone folder could not be selected. Browse to a folder containing rclone.exe."
        }
        catch {
            $script:RemoteStatus.ForeColor = [System.Drawing.Color]::Salmon
            $script:RemoteStatus.Text = "Rclone was found but failed validation: $($_.Exception.Message)"
        }
    }
    else {
        $script:RemoteStatus.Text = "Rclone was not found at '$PreferredRcloneRoot'. Browse to a folder containing a valid rclone.exe."
    }
}

if ($UiSmokeTest) {
    $smokeResult = [pscustomobject]@{
        SourceRoot = $script:SourceRoot
        WindowTitle = $script:SetupForm.Text
        ControlNames = @($script:SetupForm.Controls | ForEach-Object { $_.Name })
        ShortcutCheckedByDefault = $script:ShortcutCheck.Checked
        StartupCheckedByDefault = $script:StartupCheck.Checked
        DesktopRuntimeReady = $script:DesktopRuntimeStatus.Ready
        DesktopRuntimeMissing = @($script:DesktopRuntimeStatus.Missing)
        DefaultPreselectedPath = $defaultRoot
        StatusText = $script:RemoteStatus.Text
        ApplyEnabled = $script:ApplyButton.Enabled
        RemoteNames = @($script:RemoteDefinitions | ForEach-Object { [string]$_.Name })
        DriveChoices = @($script:RemoteGrid.Rows | ForEach-Object {
            [pscustomobject]@{
                Remote = [string]$_.Cells["remote"].Value
                Selected = [string]$_.Cells["drive"].Value
                AutoMount = [bool]$_.Cells["autoMount"].Value
                Choices = @($_.Cells["drive"].Items | ForEach-Object { [string]$_ })
            }
        })
    }
    $script:SetupForm.Dispose()
    $smokeResult | ConvertTo-Json -Depth 6 -Compress
    return
}

$null = $script:SetupForm.ShowDialog()
$script:SetupForm.Dispose()
