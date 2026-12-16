# Rclone Mission Control

![Rclone Mission Control radar mark](./favicon.svg)

Rclone Mission Control is a local Windows desktop operations centre for checking configured Rclone remotes, reviewing quota and logs, and optionally restarting explicitly managed drive mounts. Its resizable WPF window embeds the existing dashboard with WebView2; the same dashboard remains available at localhost for troubleshooting. Remote names are discovered from the colocated `rclone.exe`.

> **Preview release:** `v0.1.5-alpha`. This is an early Windows release. Monitoring works without drive mappings or WinFsp. Health checks do not restart mounts or reconnect accounts. Recovery requires an operator action.

**IMPORTANT!**
Rclone Mission Control is an independent project.
It requires an existing Rclone installation.
Monitoring does not require WinFsp or drive mappings.
Recovery and mount management require explicit user action.
The local API must not be exposed to external networks.


## Downloads

- [Latest Release](https://github.com/User-4945/rclone-mission-control/releases/latest)
- [All Releases](https://github.com/User-4945/rclone-mission-control/releases)

Stable releases are recommended for most users. Alpha and beta releases may contain unfinished functionality.

For upgrades, close the desktop window, run the new installer against the same folder, and leave **Keep saved drive mappings** selected. The installer preserves the existing rclone executable, config, Mission Control settings, drive mappings, logs, and snapshots. Refreshing the remote list discovers new remotes without writing mount preferences. To change drive letters deliberately, clear the preserve option and review the choices before applying.

Use **About → Check for updates** to find the newest eligible Windows EXE installer. Enable **Include pre-release downloads** to check for beta builds. The About page shows the installed version and links to the project contributors. Download and run the installer manually. **Settings → Appearance** offers System, Light, and Dark.

## Quick Start

1. Install Rclone and configure at least one remote.
2. Download the latest Rclone Mission Control installer from the Releases page.
3. Run the installer and select the folder containing `rclone.exe`.
4. Launch Rclone Mission Control from the Start menu.
5. Run a health check and review the detected remotes.

For advanced setup, drive mappings, diagnostics, and troubleshooting, see the sections below.

### Desktop screenshots

These screenshots show the previous desktop preview with sample remotes only.

| Light | Dark |
| --- | --- |
| ![Mission Control Light theme with radar icon and sample remotes](docs/screenshots/desktop-light.png) | ![Mission Control Dark theme with radar icon and sample remotes](docs/screenshots/desktop-dark.png) |

## Key Features

- Windows desktop dashboard
- Dynamic Rclone remote discovery
- Health checks and diagnostics
- Access, mount, quota, and inventory monitoring
- OAuth recovery workflows
- Mission Insights dashboard
- Log analysis and activity history
- Optional Windows drive mapping management
- Local-only architecture with no cloud service dependency
- Preserves settings and mappings during upgrades

## What it includes

- Dynamic remote discovery using `rclone listremotes`, including names with spaces and Unicode
- Access, mount, quota, and last-check status shown independently
- A searchable inventory, health summary, attention panel, log analysis, activity feed, and remote detail drawer
- Retention of the last successful inventory if discovery fails
- Grouped log history and diagnostic text redaction
- Manual health checks and a local background check every 10 minutes while the API is running
- Optional Windows drive mappings, configured explicitly by the operator
- Operator-triggered mount restart and OAuth recovery, with fresh-check verification
- A local PowerShell API and browser UI; no web framework, administrator rights, or machine-wide execution-policy changes
- A native desktop window with Overview, Remotes, Logs, Recovery, and Settings navigation, keyboard shortcuts, Windows appearance support, and the radar app icon

## Prerequisites

- Windows 10 or later
- Windows PowerShell 5.1 (included with Windows)
- .NET 10 Desktop Runtime (x64) and Microsoft Edge WebView2 Evergreen Runtime for the desktop shell
- An existing Rclone for Windows installation and the Rclone configuration for the Windows account that will run Mission Control
- Windows Script Host for the legacy hidden OAuth helper
- WinFsp only if you choose to mount remotes as Windows drives

No administrator rights are needed for routine installation or monitoring. The setup window checks desktop prerequisites and links to official runtime downloads if either is missing. A separate Rclone configuration path can be selected with the existing `RCLONE_CONFIG` environment variable; Mission Control does not copy, relocate, or edit the Rclone configuration.

### Desktop shell choice

WinUI 3 was evaluated, but its Windows App SDK deployment/runtime and MSIX-oriented packaging add deployment requirements to this portable side-by-side preview installer. The preview therefore uses WPF with WebView2: it installs as ordinary app files beside `rclone.exe` and keeps the existing PowerShell API and dashboard intact. Choose System, Light, or Dark under Settings → Appearance. Mission Control remembers the choice and honors Windows high contrast; external help and OAuth sign-in remain in the default browser.

## Install beside an existing Rclone executable

The installer copies the app into the same folder as the existing `rclone.exe`. Keep the source checkout separate from that installed folder.

Extract the preview ZIP to a folder, then run `MissionControlSetup.bat`. It checks `C:\Rclone\rclone.exe` first and selects that installation only if the executable passes validation. Otherwise, choose **Browse...** to select another folder containing `rclone.exe`.

If installing directly from a source checkout, first build the desktop launcher with the .NET 10 SDK:

```powershell
.\Build-PreviewRelease.ps1
```

The script publishes `MissionControl.Desktop.exe` into the source folder and builds the local preview ZIP. The release ZIP already contains the executable.

The window discovers remotes with the selected executable, offers **Open rclone config** and **Refresh remotes**, and shows exact remote names with a drive-letter dropdown. Occupied or already-assigned letters are unavailable; saved mappings are preselected. Choose **Monitoring only** to leave a remote unmapped. **Install and save preferences** copies the app alongside `rclone.exe`, revalidates the inventory and drive letters, writes `mounts.json`, and optionally creates or updates the per-user **Rclone Mission Control** Start menu shortcut with the radar icon. Saving preferences never starts mounts.

The same window can be opened from PowerShell:

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass `
  -File ".\MissionControlSetup.ps1"
```

The shortcut launches `MissionControl.Desktop.exe` in its own resizable window, uses the installed folder as its working directory, and runs without administrator privileges. The shortcut checkbox is enabled by default. The shell starts the local API if needed and reuses a verified Mission Control API on localhost. Closing the window leaves the API available; reopening reuses it. Dashboard access at `http://localhost:8080/` remains available for troubleshooting.

For unattended or scripted installation, the command-line installer remains available:

1. Find the folder that already contains `rclone.exe`. For example:

   ```text
   C:\Tools\rclone-v1.76.1-windows-amd64
   ```

2. Open PowerShell and run the installer from the source checkout. Replace the paths with your actual folders:

   ```powershell
   $source = "C:\path\to\Rclone control centre"
   $rcloneFolder = "C:\Tools\rclone-v1.76.1-windows-amd64"
   & "$source\Install-MissionControl.ps1" -RcloneInstallPath $rcloneFolder
   ```

3. Review the printed file-conflict list. Type `INSTALL` when prompted. The installer only copies its recognized application files. It does not replace `rclone.exe`, `rclone.conf`, `settings.json`, `mounts.json`, status snapshots, logs, credentials, or recovery state.

   To preview the PowerShell installer without copying files, run:

   ```powershell
   & "$source\Install-MissionControl.ps1" -RcloneInstallPath $rcloneFolder -WhatIf
   ```

   For scripted setup after reviewing the target, `-Force` skips the interactive confirmation; it still copies only the install allowlist and leaves existing local preferences untouched.

4. The installer creates `settings.json` and `mounts.json` from sanitized examples only if those local files do not already exist. Since `rclone.exe` is colocated, the default executable setting is empty and the app resolves the executable beside its scripts.

The installer is safe to rerun for an upgrade. It displays any existing recognized app files that it will replace, updates only those allowlisted files, and preserves runtime preferences and data.

## First launch and remote setup

1. To change remote mappings later, run `Setup-MissionControl.ps1` from the installed Rclone folder:

   ```powershell
   $install = "C:\Tools\rclone-v1.76.1-windows-amd64"
   & "$install\Setup-MissionControl.ps1"
   ```

   The command-line setup assistant remains available alongside the Windows setup window. It runs the colocated `rclone.exe listremotes` as your current Windows user, displays the exact names Rclone returns, and distinguishes an empty configuration from discovery errors. If no remotes exist, or you choose to edit them, it can open interactive `rclone config`. It rediscovers remotes when the editor exits.

2. For each discovered remote, press Enter to keep its existing mapping (or remain monitoring-only), enter a free drive letter such as `R:`, or enter `-` to remove the mapping. New remotes start unmapped. Existing mappings for remotes that are temporarily absent are preserved.

   Setup displays occupied and reserved letters and rejects duplicate mappings and letters used by local, network, virtual, or system drives. It saves confirmed choices to local `mounts.json`. Setup never starts a mount.

3. Drive mounts require WinFsp. If you choose a mapping without WinFsp installed, setup explains the requirement and saves the preference; monitoring still works. Install WinFsp from [winfsp.dev/rel](https://winfsp.dev/rel/) before choosing **Restart mounts**.

4. Open Mission Control from **Start menu > Rclone Mission Control**, or double-click `Start-MissionControl.bat`. The dashboard opens in its desktop window. The navigation pane provides Overview, Remotes, Logs, Recovery, and Settings; `Ctrl+1` through `Ctrl+5` switch sections.

   For browser-based troubleshooting, run:

   ```powershell
   & "$install\Start-MissionControl.ps1" -Foreground
   ```

   The desktop shell keeps the same localhost dashboard and PowerShell API. External help and provider sign-in open in the default browser.

For troubleshooting, run in a visible PowerShell window:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File "$install\Start-MissionControl.ps1" -Foreground
```

The API binds to localhost only. A different port can be used, for example `-Port 18080`; use the same port when launching the dashboard.

## Operations

- **Run health check** runs the existing monitoring check immediately. It does not start mounts or reconnect accounts.
- **Restart mounts** restarts only drives explicitly listed in `mounts.json`. The action checks WinFsp and drive availability before starting mounts.
- **Open OAuth recovery** and **Reconnect this remote** are operator-triggered. Recovery targets are checked against the current remote inventory, and success is reported only after a fresh check confirms the expected result.
- When the API is open, it schedules a health check every 10 minutes. The browser does not poll the dashboard view every few seconds.
- Monitoring-only remotes need no drive letter. Quota being unavailable is separate from access failure.

The existing mount mapping format is:

```json
{
  "mounts": [
    {
      "remote": "Exact name from rclone listremotes",
      "drive": "R:"
    }
  ]
}
```

Use an empty `"mounts": []` array for monitoring without Windows drive mounts. See [settings.example.json](./settings.example.json) and [mounts.example.json](./mounts.example.json); local copies are deliberately ignored by Git.

## Upgrade

Run the same installer command with the current source path and the same Rclone installation folder. Review the conflict preview, then confirm. The installer replaces only recognized application files. It preserves `rclone.exe`, Rclone configuration, `settings.json`, `mounts.json`, logs, snapshots, notification state, and recovery state.

## Verify the source

Run the synthetic regression suite from a source checkout:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File ".\tests\Test-MissionControl.ps1"
```

To exercise the Windows installer with a disposable copy of an existing Rclone binary and local-only alias remotes:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File ".\tests\Test-WindowsInstall.ps1" `
  -RcloneExecutable "C:\path\to\existing\rclone.exe"
```

To test the WinForms setup window, drive preference saving, and Start menu shortcut without using live accounts or mounts:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass `
  -File ".\tests\Test-WindowsSetup.ps1" `
  -RcloneExecutable "C:\path\to\existing\rclone.exe"
```

The install test uses a temporary Rclone config and local alias remotes. It does not use cloud credentials or mount drives. It also checks desktop API startup failure and API reuse.

## Screenshots

The following captures use synthetic remotes and redacted fixture logs:

![Synthetic Mission Control overview](./docs/screenshots/overview.png)

![Synthetic incident detail drawer](./docs/screenshots/incident-drawer.png)

![Synthetic verified recovery result](./docs/screenshots/recovery-result.png)

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Installer says `rclone.exe` is missing | Pass the Rclone installation folder itself, not the source checkout or the executable filename. |
| Desktop window does not open | Confirm `MissionControl.Desktop.exe` is beside `rclone.exe`; install the .NET 10 Desktop Runtime and WebView2 Evergreen Runtime if setup reports them missing. Use `Start-MissionControl.ps1 -Foreground` for browser-based troubleshooting. |
| Desktop reports the service unavailable | Select **Retry**. Open local diagnostics from the error panel or inspect `logs\api-stderr.log`; ensure the colocated `rclone.exe` and API files are present. |
| Dashboard does not load in WebView2 | Confirm the Microsoft Edge WebView2 Evergreen Runtime is installed. The dashboard remains available at `http://localhost:8080/` for troubleshooting. |
| No remotes appear | Run `rclone listremotes` in the same Windows account. Use Setup to distinguish an empty inventory from a discovery failure and open `rclone config` if needed. |
| Inventory is stale | Confirm the colocated `rclone.exe` can read its normal configuration. The last successful inventory remains visible if discovery fails. |
| A remote has no drive letter | This is valid for monitoring-only setup. Select a free drive letter in Setup only if you intend to use Windows drive mounts. |
| A drive letter is rejected | Check physical, network, virtual, system, and existing mapped drives. Setup does not reclaim occupied letters. |
| WinFsp warning appears | Monitoring remains available without WinFsp. Install WinFsp only if you intend to mount remotes as Windows drives. |
| Quota is unavailable | Some providers do not implement `rclone about`; this alone does not mean access failed. |
| OAuth recovery is not verified | Complete the provider sign-in and wait for the fresh Rclone health check. The UI will not label an unverified reconnect as recovered. |

## Diagnostics and issue reports

Open the local `/diagnostics` endpoint to download a redacted diagnostic snapshot. Redaction covers common tokens, passwords, email addresses, and user-profile paths, but review the downloaded file before sharing it. Never attach `rclone.conf`, credentials, raw private logs, or unredacted status files.

When reporting a preview issue, include:

- Windows edition/build and `rclone version`
- The step that failed and the exact non-secret error text
- Whether the issue occurs with monitoring only or with WinFsp/drive mappings
- A reviewed, redacted diagnostics file if it is useful

## Preview notes

- This preview supports Windows PowerShell 5.1 and the Windows Rclone CLI. Other shells and operating systems are not currently supported.
- The desktop window requires the .NET 10 Desktop Runtime (x64) and WebView2 Evergreen Runtime; the dashboard remains available as a localhost page for troubleshooting.
- Drive mounting depends on WinFsp and the provider/backend capabilities of Rclone. Quota APIs vary between providers.
- The API is local-only, without TLS or user authentication. Do not expose its port to a network.
- Health checks can indicate Rclone command availability but do not guarantee end-to-end availability of every provider operation.
- Historical uptime and storage trend charts are not included yet.

See the [v0.1.0-preview release notes](./docs/release-notes-v0.1.0-preview.md) and [roadmap](./docs/roadmap.md).

## Who Is This For?

Rclone Mission Control is designed for users who:

- Manage multiple Rclone remotes
- Use Windows drive mounts
- Want visibility into remote health
- Need help diagnosing authentication or mount issues
- Want a central dashboard for monitoring Rclone activity

It is intended as a companion application for Rclone rather than a replacement.

## Feedback and Bug Reports

Found a bug or have a feature suggestion?

[Open a GitHub Issue](https://github.com/User-4945/rclone-mission-control/issues)

Please include:
- Mission Control version
- Windows version
- Rclone version
- Steps to reproduce
- Relevant error messages
- Redacted diagnostics, if appropriate

Never share Rclone credentials or authentication tokens.

## License

MIT. See [LICENSE](./LICENSE).

Rclone Mission Control is an independent monitoring, diagnostics, and recovery companion for Rclone. It is not affiliated with, endorsed by, sponsored by, or maintained by the Rclone project or its contributors. Rclone is a separate project with its own maintainers, community, and documentation.
