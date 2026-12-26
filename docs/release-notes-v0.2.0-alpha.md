# v0.2.0-alpha — preparation notes

This document tracks work that prepares the **v0.2.0-alpha** development line. It is not a published release until a matching Git tag and GitHub release exist.

`v0.1.2` remains the latest stable release until a later promotion. `v0.1.9-alpha.1` remains the latest published prerelease until a newer prerelease is tagged.

## Goals

- Harden public download discovery (GitHub Pages) so stable and prerelease channels resolve independently.
- Surface published EXE SHA-256 digests on the project site when present in release notes.
- Keep installer payload allowlist contract checks mandatory.
- Advance transparent code-signing readiness without claiming any unsigned build is signed.
- Expand diagnostics roadmap items (log filtering, recovery history) for subsequent alpha builds.

## Included on `main` since v0.1.9-alpha.1 (candidates)

- Hide PowerShell host during sign-in startup
- Harden AutoMount startup recovery
- Improve GitHub Pages downloads and trust
- Deterministic health-state tests and PowerShell 7–safe synthetic API tests
- Transparent code-signing compliance preparation
- GitHub Pages landing redesign
- Centralized product version metadata for the desktop app, setup EXE, ZIP,
  Installed Apps entry and install manifest

## Safety (unchanged)

- Packages contain Mission Control files only; Rclone binaries, configuration and credentials are never bundled.
- Existing `settings.json`, `mounts.json`, logs, snapshots and Rclone configuration remain preserved during upgrades.
- Existing Git tags are never rewritten; corrective builds receive a new version and tag.
