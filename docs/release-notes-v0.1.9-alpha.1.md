# v0.1.9-alpha.1 — Setup Payload Hotfix

`v0.1.9-alpha.1` is a corrective development pre-release. `v0.1.2` remains the latest stable release.

## Fixed

- Restored `mount-preferences.ps1` to the Windows setup EXE and optional ZIP payload.
- Added a build-time contract check that fails when the release allowlist omits any file required by `Install-MissionControl.ps1`.
- Preserved the Fluent desktop, all-remotes drive-letter controls and verified in-app update workflow introduced in `v0.1.9-alpha`.

## Safety

- The installer and ZIP contain Mission Control files only; Rclone binaries, configuration and credentials are not bundled.
- Existing `settings.json`, `mounts.json`, logs, snapshots and Rclone configuration remain preserved during upgrades.
- `v0.1.9-alpha` remains available unchanged for release-history integrity, but users should install this corrective build instead.
