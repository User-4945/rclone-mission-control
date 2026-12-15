# Rclone Mission Control v0.1.4-alpha

A Windows desktop pre-release with a more compact monitoring console and clearer contrast.

- Health actions sit under the status header. The remote inventory has its own bordered surface, and the desktop displays a compact command-and-status layout.
- Light and Dark use separate text, surface, focus, and severity colors. Windows high-contrast mode keeps system colors.
- The EXE contains the Mission Control setup payload and its setup runtime. The ZIP contains the Mission Control project files and desktop app. Neither package bundles an rclone installation or local runtime data.
- Install into the folder containing your existing rclone.exe. Close the app before upgrading and keep **Keep saved drive mappings** checked.
