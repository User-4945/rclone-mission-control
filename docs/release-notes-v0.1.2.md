# Rclone Mission Control v0.1.2

Rclone Mission Control v0.1.2 promotes the tested v0.1.2-beta desktop line to a stable Windows release. The beta release, tag, and assets remain available unchanged.

## Highlights

- Native Windows desktop window with the radar icon and an embedded local dashboard.
- Dynamic discovery of actual Rclone remote names, including spaces and Unicode.
- Independent access, mount, quota, log, and last-check signals.
- Explicit drive-letter mappings with occupied and duplicate drive validation.
- Operator-triggered mount restart and OAuth recovery with fresh verification.
- System, Light, and Dark appearance modes.
- Guided Windows x64 EXE setup plus an optional ZIP package.

## Safety and compatibility

- Setup requires an existing `rclone.exe` and never packages or replaces it.
- Existing Rclone configuration, credentials, remotes, `settings.json`, `mounts.json`, logs, snapshots, and recovery state are excluded from release packages and preserved on upgrade.
- A conservative allowlist-only uninstaller removes Mission Control application files while preserving Rclone, configuration, mappings, logs, snapshots, recovery state, and unrelated files.
- New installs use standard WinFsp disk mounts by default after disposable validation showed more reliable startup than network mode. Existing `settings.json` mount options are preserved unchanged during upgrades.
- Health checks remain monitoring-only. Mount restart and OAuth reconnect require an explicit operator action.
- Drive mounting requires WinFsp; monitoring does not.
- The Windows installer is unsigned.

## Upgrade

Close Mission Control, run the v0.1.2 installer against the existing Rclone folder, and leave **Keep saved drive mappings** enabled. Review the selected Rclone folder and remote mappings before applying setup.
