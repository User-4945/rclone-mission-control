# v0.1.9-alpha — Fluent Operations

`v0.1.9-alpha` is an in-development release. It has not been published or promoted to stable.

## In this development build

- Every discovered Rclone remote has an inline drive-letter selector.
- One validated save writes `mounts.json`, updates the owned Startup Apps entry and restarts only Mission Control-managed mounts.
- The desktop shell uses Fluent navigation, controls, cards and Windows 11 window treatment with accessible light, dark and high-contrast fallbacks.
- The updater can download the exact installer asset from the official GitHub release, verify its published size and SHA-256 digest, request confirmation and start setup in one flow.
- Update setup reuses the installed application's saved external Rclone path and installation directory.
- The GitHub Pages site reflects the current stable, preview and development channels without presenting development work as published.

## Safety

- Rclone binaries, configuration and credentials are never bundled into update assets.
- Existing `settings.json`, `mounts.json`, logs and status history remain runtime-owned and are preserved during upgrades.
- The app will not execute an installer when GitHub does not provide a valid SHA-256 digest or when size/hash verification fails.
- Historical tags and release assets are not rewritten by this development work.
