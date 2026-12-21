# Third-party notices

Rclone Mission Control's original source code is licensed under the [MIT License](LICENSE). The application uses or redistributes the components listed below. The corresponding licence and notice texts are included in the `licenses` directory and are installed with the application.

## Microsoft.Web.WebView2 SDK

- Package: `Microsoft.Web.WebView2`
- Version used by this release line: `1.0.4402.50`
- Licence: BSD 3-Clause-style Microsoft licence
- Files: [licence](licenses/Microsoft.Web.WebView2-LICENSE.txt) and [third-party notice](licenses/Microsoft.Web.WebView2-NOTICE.txt)

The SDK is incorporated into the framework-dependent Mission Control desktop executable. The Microsoft Edge WebView2 Runtime is an external prerequisite and is not bundled in Mission Control release archives.

## Microsoft .NET and Windows Desktop components

- Framework: .NET 10 for Windows, WPF and Windows Forms
- Licence materials: [Microsoft .NET Library terms](licenses/Microsoft.NET-Library-LICENSE.txt) and [Windows Desktop third-party notices](licenses/Microsoft.WindowsDesktop-THIRD-PARTY-NOTICES.txt)

The Mission Control desktop executable is framework-dependent and uses the separately installed .NET Desktop Runtime. The setup executable is self-contained and therefore includes Microsoft redistributable runtime/framework components. Microsoft identifies some Windows-specific runtime components under the .NET Library or Windows SDK terms; those components are disclosed as redistributable System Libraries rather than Mission Control project code.

## External prerequisites not bundled

Rclone, WinFsp and the Microsoft Edge WebView2 Runtime are not included in Mission Control release packages. Their respective licences and privacy terms apply when a user installs or operates them.

No third-party notice grants permission to use a contributor's or vendor's name to endorse Rclone Mission Control. Rclone Mission Control is independent from and is not endorsed by the official Rclone project or Microsoft.
