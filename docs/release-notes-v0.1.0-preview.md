# Rclone Mission Control v0.1.0-preview

**Release state:** pre-release  
**Platform:** Windows 10 or later; Windows PowerShell 5.1  
**Desktop runtime:** .NET 10 Desktop Runtime (x64) and Microsoft Edge WebView2 Evergreen Runtime  
**Rclone:** CLI-compatible Windows releases; verified locally with Rclone v1.76.1  
**Windows verification environment:** Windows 11 Pro, build 26300

## Included

- Windows installer that places Mission Control beside an existing `rclone.exe`
- WinForms setup window with folder browsing, live remote discovery, optional drive choices, and per-user Start menu shortcut creation
- Safe reinstall behavior that previews recognized application-file conflicts and preserves the user's Rclone executable, configuration, Mission Control preferences, mount mappings, snapshots, and logs
- WPF desktop shell with WebView2, radar app icon, resizable window, and Overview/Remotes/Logs/Recovery/Settings navigation
- Per-user Start menu shortcut that opens the desktop app; shell starts or reuses the localhost PowerShell API
- Persistent System, Light, and Dark appearance, Windows high contrast, and clearer dashboard text, status, and log colors; compact navigation and Ctrl+1 through Ctrl+5 keyboard navigation
- External help and OAuth sign-in remain in the default browser; the localhost dashboard remains available for troubleshooting
- Dynamic `rclone listremotes` discovery with exact remote names and rediscovery after `rclone config`
- Optional operator-selected drive mappings with duplicate/occupied-letter checks
- Monitoring-only setup without WinFsp; explicit WinFsp check before drive-mount restart
- Searchable operations dashboard with access, mount, quota, health, event history, troubleshooting, and recovery details
- Local health check API, periodic checks while the API is running, SVG favicon, and redacted diagnostic export
- Synthetic test suite for legacy snapshots, encoding, local API, and verified recovery behavior

## Verification performed

- Clean installation and upgrade into an isolated folder containing an existing Rclone executable, with spaces and Unicode in the path
- Synthetic remotes created with the Rclone `alias` backend pointing only to a temporary local directory
- Empty inventory, names with spaces and Unicode, first health check, newly added remote discovery, monitoring-only mappings, and occupied system drive rejection
- Installer re-run preserving operator settings, mount preferences, status snapshot, and the original Rclone binary
- Local API startup, first check, and SVG favicon content type
- Desktop shell build, local API reuse, and readable startup failure verification
- Existing Mission Control synthetic regression suite

The verification uses a temporary `RCLONE_CONFIG`, does not connect to cloud accounts, and does not start mounts.

## Known preview limits

- Windows PowerShell 5.1 and Windows only; no macOS/Linux support
- Desktop window requires .NET 10 Desktop Runtime (x64) and WebView2 Evergreen Runtime; setup links to the official prerequisites
- Drive mounts require WinFsp and a free drive letter; monitoring does not
- Provider quota support varies
- Local API is loopback-only but has no TLS or user authentication; do not expose it to a network
- Historical uptime, storage trends, error-frequency analytics, and recovery-success reporting remain future work

## Install

Extract the preview ZIP and run `MissionControlSetup.bat`; browse to the folder containing the existing `rclone.exe` if it is not at `C:\Rclone`. Setup writes optional drive preferences only and creates the per-user Start menu shortcut without starting mounts.

To install from a source checkout, use the source folder and the folder containing the existing Rclone executable:

```powershell
$source = "C:\path\to\Rclone control centre"
$rcloneFolder = "C:\path\to\rclone-windows-amd64"
& "$source\Build-PreviewRelease.ps1"
& "$source\Install-MissionControl.ps1" -RcloneInstallPath $rcloneFolder
& "$rcloneFolder\Setup-MissionControl.ps1"
```

Building from source requires the .NET 10 SDK. Review the installer's conflict list and type `INSTALL` to proceed. Setup only saves drive mappings; it does not mount drives.

Open the desktop app from Start menu > **Rclone Mission Control**. The .NET SDK is needed only to build the app from source; the release ZIP includes the built launcher.

## Reporting an issue

Report the Windows build, `rclone version`, steps to reproduce, and the non-secret error text. If needed, download `/diagnostics`, review its redactions, and attach only the reviewed output. Do not include Rclone configuration, credentials, or private logs.
