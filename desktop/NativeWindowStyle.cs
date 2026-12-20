using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;

namespace MissionControl.Desktop;

internal static class NativeWindowStyle
{
    private const int DwmWindowAttributeUseImmersiveDarkMode = 20;
    private const int DwmWindowAttributeWindowCornerPreference = 33;
    private const int DwmWindowAttributeSystemBackdropType = 38;
    private const int RoundedCorners = 2;
    private const int BackdropNone = 1;
    private const int BackdropMainWindow = 2;

    [DllImport("dwmapi.dll", PreserveSig = true)]
    private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int valueSize);

    internal static void Apply(Window window, bool dark, bool highContrast)
    {
        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22000)) return;
        var handle = new WindowInteropHelper(window).Handle;
        if (handle == IntPtr.Zero) return;

        var darkValue = dark && !highContrast ? 1 : 0;
        _ = DwmSetWindowAttribute(handle, DwmWindowAttributeUseImmersiveDarkMode,
            ref darkValue, sizeof(int));
        var corners = RoundedCorners;
        _ = DwmSetWindowAttribute(handle, DwmWindowAttributeWindowCornerPreference,
            ref corners, sizeof(int));
        var backdrop = highContrast ? BackdropNone : BackdropMainWindow;
        _ = DwmSetWindowAttribute(handle, DwmWindowAttributeSystemBackdropType,
            ref backdrop, sizeof(int));
    }
}
