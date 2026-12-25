# Roadmap

## v0.2.0-alpha preparation

Focus areas for the next development line:

- **Release trust** — clearer stable vs prerelease channels on GitHub Pages, published SHA-256 visibility, and progress toward transparent code signing under a new tag (never rewriting existing tags).
- **Installer reliability** — keep the release allowlist contract check mandatory; expand disposable install/upgrade coverage across Windows and Rclone versions.
- **Diagnostics depth** — filterable log explorer, bounded recovery history, and stronger correlation between observations and operator actions.
- **Pages & discovery** — reliable Pages deployment from `docs/`, soft-failing live release lookup, and accurate channel messaging.

## Preview priorities

- Log explorer with filtering and better event correlation
- Historical storage usage and health trends
- Probe-based availability checks that distinguish API reachability from provider-specific operations
- Verified recovery history and recovery success rates
- More install and upgrade checks across supported Windows and Rclone versions

## Later

- Exportable, privacy-reviewed incident bundles
- Optional scheduled task integration with explicit user consent
- Further accessibility and narrow-window refinement
- Stable promotion of the AutoMount / Fluent desktop line after signing and extended validation
