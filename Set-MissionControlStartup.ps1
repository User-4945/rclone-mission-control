[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet("Status","Enable","Disable")][string]$Action,
    [switch]$LaunchDesktop,
    [switch]$MountDrives,
    [switch]$Minimized,
    [string]$StartupDirectory = [Environment]::GetFolderPath("Startup")
)
$ErrorActionPreference = "Stop"
$path = Join-Path $StartupDirectory "Rclone Mission Control.lnk"
$identity = "Rclone Mission Control - Windows sign-in"

if (-not ("MissionControlStartup.ShellLink" -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace MissionControlStartup
{
    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellLinkW
    {
        [PreserveSig] int GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder value, int count, IntPtr data, uint flags);
        [PreserveSig] int GetIDList(out IntPtr value);
        [PreserveSig] int SetIDList(IntPtr value);
        [PreserveSig] int GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder value, int count);
        [PreserveSig] int SetDescription([MarshalAs(UnmanagedType.LPWStr)] string value);
        [PreserveSig] int GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder value, int count);
        [PreserveSig] int SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string value);
        [PreserveSig] int GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder value, int count);
        [PreserveSig] int SetArguments([MarshalAs(UnmanagedType.LPWStr)] string value);
        [PreserveSig] int GetHotkey(out short value);
        [PreserveSig] int SetHotkey(short value);
        [PreserveSig] int GetShowCmd(out int value);
        [PreserveSig] int SetShowCmd(int value);
        [PreserveSig] int GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder value, int count, out int index);
        [PreserveSig] int SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string value, int index);
        [PreserveSig] int SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string value, uint reserved);
        [PreserveSig] int Resolve(IntPtr window, uint flags);
        [PreserveSig] int SetPath([MarshalAs(UnmanagedType.LPWStr)] string value);
    }

    [ComImport, Guid("0000010B-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPersistFile
    {
        [PreserveSig] int GetClassID(out Guid value);
        [PreserveSig] int IsDirty();
        [PreserveSig] int Load([MarshalAs(UnmanagedType.LPWStr)] string name, uint mode);
        [PreserveSig] int Save([MarshalAs(UnmanagedType.LPWStr)] string name, [MarshalAs(UnmanagedType.Bool)] bool remember);
        [PreserveSig] int SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string name);
        [PreserveSig] int GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string name);
    }

    public static class ShellLink
    {
        static readonly Guid ClassId = new Guid("00021401-0000-0000-C000-000000000046");

        public static string[] Read(string path)
        {
            object instance = Activator.CreateInstance(Type.GetTypeFromCLSID(ClassId));
            try
            {
                Marshal.ThrowExceptionForHR(((IPersistFile)instance).Load(path, 0));
                IShellLinkW link = (IShellLinkW)instance;
                StringBuilder target = new StringBuilder(32768);
                StringBuilder arguments = new StringBuilder(32768);
                StringBuilder description = new StringBuilder(32768);
                Marshal.ThrowExceptionForHR(link.GetPath(target, target.Capacity, IntPtr.Zero, 0));
                Marshal.ThrowExceptionForHR(link.GetArguments(arguments, arguments.Capacity));
                Marshal.ThrowExceptionForHR(link.GetDescription(description, description.Capacity));
                return new[] { target.ToString(), arguments.ToString(), description.ToString() };
            }
            finally { Marshal.FinalReleaseComObject(instance); }
        }

        public static void Write(string path, string target, string arguments, string workingDirectory, string description, string icon)
        {
            object instance = Activator.CreateInstance(Type.GetTypeFromCLSID(ClassId));
            try
            {
                IShellLinkW link = (IShellLinkW)instance;
                Marshal.ThrowExceptionForHR(link.SetPath(target));
                Marshal.ThrowExceptionForHR(link.SetArguments(arguments));
                Marshal.ThrowExceptionForHR(link.SetWorkingDirectory(workingDirectory));
                Marshal.ThrowExceptionForHR(link.SetDescription(description));
                Marshal.ThrowExceptionForHR(link.SetIconLocation(icon, 0));
                Marshal.ThrowExceptionForHR(link.SetShowCmd(1));
                Marshal.ThrowExceptionForHR(((IPersistFile)instance).Save(path, true));
            }
            finally { Marshal.FinalReleaseComObject(instance); }
        }
    }
}
'@
}

$exists = Test-Path -LiteralPath $path -PathType Leaf
$properties = if ($exists) { [MissionControlStartup.ShellLink]::Read($path) } else { @("", "", "") }
if ($exists -and $properties[2] -cne $identity) {
    throw "The shortcut name is in use by another entry. No changes were made."
}
if ($Action -eq "Status") {
    return [pscustomobject]@{Enabled=$exists;Path=$path;Arguments=$properties[1]}
}
if ($Action -eq "Disable") {
    if ($exists -and $PSCmdlet.ShouldProcess($path,"Remove Mission Control sign-in shortcut")) {
        [IO.File]::Delete($path)
    }
    return
}
if (-not $LaunchDesktop -and -not $MountDrives) {throw "Select desktop launch or automatic mounting."}
if ($Minimized -and -not $LaunchDesktop) {throw "Start minimized requires desktop launch."}
$script = Join-Path $PSScriptRoot "Invoke-MissionControlSignIn.ps1"
if (-not (Test-Path -LiteralPath $script -PathType Leaf)) {throw "Sign-in script missing."}
if ($PSCmdlet.ShouldProcess($path,"Create or repair Mission Control sign-in shortcut")) {
    $flags = @()
    if ($LaunchDesktop) {$flags += "-LaunchDesktop"}
    if ($MountDrives) {$flags += "-MountDrives"}
    if ($Minimized) {$flags += "-Minimized"}
    $arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $script + '" ' + ($flags -join " ")
    [MissionControlStartup.ShellLink]::Write(
        $path,
        (Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"),
        $arguments,
        $PSScriptRoot,
        $identity,
        (Join-Path $PSScriptRoot "mission-control.ico")
    )
}
