# Privacy policy

Rclone Mission Control is a local Windows companion for an existing Rclone installation. It does not operate a Mission Control cloud service, require a Mission Control account, display advertising or include analytics or product telemetry.

## Information stored locally

Mission Control can store the following information on the Windows computer where it is installed:

- the configured path to the user's existing `rclone.exe`;
- Mission Control settings and appearance/update preferences;
- user-selected remote-to-drive mappings and AutoMount choices;
- health snapshots, recent event history, local diagnostic logs and recovery state;
- a WebView2 user-data folder used by the embedded local dashboard; and
- verified update installers downloaded from the official GitHub release page.

These files are operational data owned by the local installation. The release packages do not contain a user's `rclone.conf`, OAuth tokens, remotes, settings, mappings, logs or snapshots.

## Network communication

Mission Control does not transfer information to systems controlled by the project maintainer. It communicates with other networked systems only for the following documented purposes:

1. **Configured cloud remotes.** Health checks, storage queries, mounts and recovery operations invoke the user's existing Rclone installation. Rclone communicates with the providers and endpoints configured by the user in `rclone.conf`, under Rclone's and those providers' privacy terms.
2. **GitHub release checks.** Mission Control can contact `api.github.com` to check the public `User-4945/rclone-mission-control` releases. Startup update checks are enabled by default and can be disabled in the app's About and Updates page.
3. **Installer downloads.** An installer is downloaded from the official GitHub release asset URL only after the user chooses to download an offered update. Mission Control verifies the published size and SHA-256 digest before offering to run it.
4. **User-opened links and tools.** The app opens documentation, contributor pages, prerequisite downloads or Rclone configuration only after the user selects the corresponding action.
5. **Local dashboard.** The desktop app and scripts communicate with the Mission Control API over `localhost`. The API is intended for the local computer only and must not be exposed to an external network.

The GitHub repository and GitHub Pages website are hosted by GitHub and are therefore subject to GitHub's own logging and privacy practices. This project does not add third-party analytics to the website.

## Diagnostic information

Diagnostic exports remain local until the user chooses to share them. Users should review exports before opening a public issue and must not upload `rclone.conf`, OAuth tokens, credentials, personal cloud data or unredacted sensitive logs.

## Uninstallation and retention

The uninstaller removes verified Mission Control application files and Mission Control-owned shortcuts. It preserves user settings, mappings, logs and snapshots unless the user explicitly removes them. It never removes Rclone, `rclone.conf` or configured remotes.

## Changes and questions

Material privacy changes will be documented in the repository and release notes. Questions or reports can be opened through the project's [GitHub issue tracker](https://github.com/User-4945/rclone-mission-control/issues).
