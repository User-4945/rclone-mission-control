# Rclone Mission Control

**A Windows desktop dashboard for monitoring, diagnosing and managing Rclone remotes.**

![Rclone Mission Control radar logo](./favicon.svg)

[**Download latest stable release**](https://github.com/User-4945/rclone-mission-control/releases/latest) · [All releases](https://github.com/User-4945/rclone-mission-control/releases) · [Privacy](./PRIVACY.md) · [Security](./SECURITY.md) · [Code signing](./CODE_SIGNING_POLICY.md) · [Report a bug](https://github.com/User-4945/rclone-mission-control/issues) · [Discussions](https://github.com/User-4945/rclone-mission-control/discussions)

> **Current stable release:** `v0.1.2`. Development builds are published as GitHub pre-releases. Monitoring works without drive mappings or WinFsp. Health checks do not restart mounts or reconnect accounts. Recovery and automatic mounting require explicit operator preferences.

> **Release status:** `v0.1.2` is the latest stable release. `v0.1.9-alpha.1` is the current published development pre-release; it corrects the incomplete setup payload in `v0.1.9-alpha`. Preparation for **v0.2.0-alpha** (Pages channel reliability, checksum visibility, signing readiness, deeper diagnostics) has begun on `main` (PR #8 merged); no `v0.2.0-alpha` tag or release has been published yet.
>
> **Independent project:** Not affiliated with, endorsed by or maintained by the official Rclone project. Rclone must be installed separately.

## Screenshots

These screenshots use sample remotes and sanitised data.

| Light mode | Dark mode |
| --- | --- |
| ![Light theme desktop](./docs/screenshots/desktop-light.png) | ![Dark theme desktop](./docs/screenshots/desktop-dark.png) |

[Overview](./docs/screenshots/overview.png) · [Incident detail](./docs/screenshots/incident-drawer.png) · [Recovery result](./docs/screenshots/recovery-result.png)

## Why Mission Control?

Managing several Rclone cloud remotes can mean switching between commands, logs and drive mappings. Mission Control brings remote health, storage information and diagnostics together in a local desktop window. It is a **companion to Rclone**, not a replacement.

## What's available

- **Remote discovery:** `rclone listremotes`, including names containing spaces and Unicode characters.
- **Independent health signals:** access, Windows mount status, quota and recent checks.
- **Mission Insights:** failure streaks, latest healthy observations, access probe timings and attention items.
- **Diagnostics:** searchable inventory, logs, recent events, remote details and redacted exports.
- **Operator-led recovery:** managed mount restarts and OAuth reconnect, followed by fresh verification.
- **Desktop experience:** WPF window with WebView2, keyboard navigation, and System, Light and Dark appearance modes.
- **Monitoring-only mode:** no drive mapping or WinFsp required for monitoring.

### Operation AutoMount pre-release

`v0.1.9-alpha.1` builds on the independent installer and AutoMount work with all-remotes drive editing, a Fluent desktop shell, and a verified in-app installer flow. New remotes are discovered dynamically and remain monitoring-only until the operator assigns a drive.

## Download and install

### Requirements

- Windows 10 or later; Windows PowerShell 5.1.
- An existing [Rclone](https://rclone.org/) installation and configured Rclone remotes.
- Microsoft Edge WebView2 Evergreen Runtime for the desktop window. The **Windows Setup EXE** is self-contained and does not require a separate .NET installation to run setup; the installed **Desktop app (`MissionControl.Desktop.exe`)** is framework-dependent and requires the **.NET 10 Desktop Runtime (x64)**.
- [WinFsp](https://winfsp.dev/) **only** if mounting remotes to Windows drive letters.

### Quick start

1. Install Rclone and configure a remote.
2. Download the **Windows Setup EXE** from [Releases](https://github.com/User-4945/rclone-mission-control/releases). The published installer is **unsigned**; an optional ZIP is also available.
3. Close any running Mission Control window and run setup.
4. Select the existing folder containing `rclone.exe`. Beginning with `v0.1.8-alpha-3`, Mission Control installs independently under `%LOCALAPPDATA%\\Programs\\Rclone Mission Control` and references Rclone in its existing location.
5. Inspect the discovered remotes. Choose a free drive letter or **Monitoring only**, opt individual remotes into **Mount at sign-in**, and review the separate **Start Mission Control when I sign in** choice.
6. Launch **Rclone Mission Control** from the Start menu and run a health check.

For ZIP installation, extract the archive and run `MissionControlSetup.bat`.

### Change mount preferences

The setup window contains per-remote drive-letter and **Mount at sign-in** controls. The dashboard's **Remote inventory** also lists every remote returned by Rclone with a drive-letter dropdown. New remotes appear automatically as **Monitoring only**. Select the mappings you want, then choose **Save & restart mounts** to atomically update `mounts.json`, synchronize Mission Control's owned Startup Apps entry, stop only previously managed mounts, and verify the restarted mappings. Occupied or duplicate drive letters are rejected. AutoMount remains disabled unless you explicitly configure it.

The normal GUI setup registers Mission Control in the current user's Windows Startup Apps list by default. This is separate from the Start menu shortcut. Dashboard preference saves safely update Mission Control's owned Startup Apps shortcut; an unrelated shortcut with the same name is never overwritten. Uninstall removes only shortcuts that can be verified as belonging to that Mission Control installation.

The `mounts.json` format is:

```json
{
  "mounts": [
    { "remote": "Example Drive", "drive": "R:", "autoMount": true }
  ]
}
```

Use `{ "mounts": [] }` to monitor without mounts. See [mounts.example.json](./mounts.example.json) and [settings.example.json](./settings.example.json).

## Using the dashboard

- **Overview:** Run health checks and review status.
- **Remotes:** Search every configured remote, edit drive letters as one validated set, save `mounts.json`, and restart only Mission Control-managed mounts.
- **Logs:** Investigate warning categories and activity.
- **Recovery:** Confirm the target before attempting mount or OAuth recovery.
- **Settings:** Select appearance and review preferences.
- **Releases:** Check for updated builds, then download and run the installer manually.

The app can expose a troubleshooting dashboard at `http://localhost:8080/`. Its API is intended for **localhost only**; never expose it to an external network. A successful health check does not guarantee every operation supported by a cloud provider will work.

## Upgrade and removal safety

For an upgrade, close Mission Control, select the same existing Rclone folder, and preserve saved drive mappings. The independent installer updates only Mission Control files and leaves `rclone.exe`, Rclone configuration, remotes, credentials, logs and user preferences intact.

**Do not delete your Rclone directory to remove an old Mission Control installation.** Legacy files may share a folder with Rclone. Review an exact list of exclusively Mission Control-owned files before any manual cleanup; never delete `rclone.exe`, `rclone.conf` or configured remotes.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| No remotes | Run `rclone listremotes` under the same Windows account and review the configured `rclone.exe` path. |
| No drive letter | The remote may be in monitoring-only mode; check settings and WinFsp. |
| Drive letter rejected | It may be occupied by a local, network or virtual drive. |
| Desktop does not open | Check the WebView2 Evergreen Runtime; try `Start-MissionControl.ps1 -Foreground`. |
| Quota unavailable | Some providers do not support Rclone's quota reporting. |
| Recovery unsuccessful | Review fresh health checks and diagnostic logs rather than assuming success. |

## Report bugs and suggest features

[**Open a GitHub issue**](https://github.com/User-4945/rclone-mission-control/issues) with:

- Mission Control, Windows and Rclone versions.
- Steps to reproduce the problem.
- Non-secret error messages.
- A **reviewed, redacted** diagnostics export, if useful.

Never upload `rclone.conf`, OAuth tokens, personal cloud data or unredacted logs. Discuss ideas in [GitHub Discussions](https://github.com/User-4945/rclone-mission-control/discussions).

## Developers and testers

Development regression scripts use synthetic remotes and disposable configurations. From a source checkout:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\\tests\\Test-MissionControl.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\\tests\\Test-AutoMountPreferences.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\\tests\\Test-StartupRegistration.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\\tests\\Test-UninstallCleanup.ps1" -RcloneExecutable "C:\\path\\to\\rclone.exe"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\\tests\\Test-WindowsInstall.ps1" -RcloneExecutable "C:\\path\\to\\rclone.exe"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\\tests\\Test-WindowsSetup.ps1" -RcloneExecutable "C:\\path\\to\\rclone.exe"
```

A passing isolated regression check does not prove an unreleased installer or live cloud-mount behaviour is safe. Test installers on disposable Windows environments, and never run destructive tests against real cloud accounts.

[Roadmap](./docs/roadmap.md) · [v0.2.0-alpha preparation](./docs/release-notes-v0.2.0-alpha.md) · [v0.1.9-alpha.1 notes](./docs/release-notes-v0.1.9-alpha.1.md) · [v0.1.9-alpha notes](./docs/release-notes-v0.1.9-alpha.md) · [v0.1.8-alpha-3 notes](./docs/release-notes-v0.1.8-alpha-3.md)

## Privacy, dependencies and code signing

Mission Control does not include analytics, advertising, an account system or a project-operated cloud service. It communicates with configured cloud providers through Rclone, checks GitHub for releases when update checks are enabled, and serves its dashboard only on localhost. See the full [privacy disclosure](./PRIVACY.md).

Release packages contain only Mission Control files and documented redistributable runtime components; they never contain `rclone.exe`, `rclone.conf`, credentials, logs or live snapshots. Dependency licences and notices are indexed in [THIRD-PARTY-NOTICES.md](./THIRD-PARTY-NOTICES.md).

Current published installers are unsigned. The project is preparing a transparent, manually approved signing workflow described in [CODE_SIGNING_POLICY.md](./CODE_SIGNING_POLICY.md). A release must not be described as signed until its published files have been independently verified.

Planned service attribution: **Free code signing provided by [SignPath.io](https://signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).** The project has not yet claimed acceptance or that any existing release carries this signature.

## Licence

MIT. See [LICENSE](./LICENSE).

Thanks to the Rclone project and its community. **Rclone Mission Control is independent and is not affiliated with, sponsored by, endorsed by or maintained by the official Rclone project.**
