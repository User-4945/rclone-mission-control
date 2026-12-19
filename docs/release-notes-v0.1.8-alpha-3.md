# v0.1.8-alpha-3 — Operation AutoMount

This alpha introduces an independent per-user Windows installation and an opt-in startup mounting workflow. Mission Control continues to use the existing Rclone executable and configuration without copying or modifying either one.

## Included

- Independent installation under `%LOCALAPPDATA%\Programs\Rclone Mission Control`
- Windows Installed Apps registration and a manifest-verified uninstaller
- Import of existing Mission Control settings, drive mappings, status and recovery state
- Dynamic discovery of remotes through `rclone listremotes`
- Per-mapping `autoMount` preferences, with legacy mappings defaulting to disabled
- Current-user Windows sign-in shortcut management for desktop launch and AutoMount
- Drive-letter validation, occupied-letter detection and monitoring-only operation
- Stable, Beta and Alpha update channels with verified EXE downloads
- Installer download progress, SHA-256 verification, deferral and version skipping

## Safety behavior

- New remotes are discovered without being mounted automatically.
- AutoMount starts only mappings with `autoMount: true`.
- Duplicate and occupied drive letters are rejected.
- Mount restart ownership requires the configured Rclone executable, remote, drive and log path to match.
- The uninstaller removes only unchanged files recorded in its installation manifest. Local settings, mappings, logs and edited files remain in place.
- Migration leaves the legacy installation untouched. Legacy cleanup requires a separate reviewed deletion list and explicit approval.

## Upgrade notes

Close Mission Control before installing. Select the folder containing the existing `rclone.exe`, keep saved mappings enabled, and review Windows sign-in and AutoMount preferences after setup. Existing mappings remain opt-out until AutoMount is explicitly enabled.

## Validation gate

The release runner builds and audits the EXE and ZIP, exercises a synthetic GUI installation, verifies the Installed Apps entry, mounts an isolated alias remote on a disposable drive twice to check duplicate prevention, uninstalls the fixture, backs up live Mission Control state, verifies eight mapped remotes with read-only root listings, migrates the state, and re-verifies it before creating a GitHub draft. The draft becomes public only after both uploaded SHA-256 digests match.

## Known limitations

- Windows 10 or later, WinFsp, WebView2 and the .NET 10 Desktop Runtime are required for the complete desktop and mounting workflow.
- AutoMount is intentionally opt-in for each mapping.
- Legacy Mission Control files are not removed by this release.
