# Rclone Mission Control v0.1.2-beta

A Windows desktop preview for monitoring, diagnosing, and recovering rclone remotes.

- Self-contained Windows x64 EXE setup with a radar icon, plus an optional ZIP.
- Existing rclone configs, settings, drive mappings, logs, and snapshots are preserved on upgrades. Setup leaves drive mappings untouched by default.
- **Settings → Check for updates** opens GitHub Releases so you can choose and install a newer build.
- System, Light, and Dark appearance modes, with improved radar favicon contrast in the light palette.

Close the app before upgrading. Run the installer against the existing rclone folder and keep saved drive mappings selected. Monitoring does not require WinFsp. Desktop launch requires the .NET 10 Desktop Runtime (x64) and WebView2 Evergreen.
