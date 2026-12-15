using Microsoft.Win32;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Navigation;
using System.Windows.Threading;

namespace MissionControl.Desktop;

public partial class MainWindow : Window
{
    private Uri DashboardUri => new($"http://localhost:{App.ApiPort}/");
    private bool _initializationRunning;
    private bool _webViewReady;
    private UpdateChecker.UpdateOffer? _updateOffer;
    private const string PreferencesKey = @"Software\RcloneMissionControl";

    public MainWindow()
    {
        InitializeComponent();
        InstalledVersionLabel.Text = $"Installed version: {UpdateChecker.InstalledVersion}";
        LocalServiceUrl.Text = DashboardUri.AbsoluteUri;
        DiagnosticsLink.NavigateUri = new Uri(DashboardUri, "diagnostics");
        DashboardView.CreationProperties = new CoreWebView2CreationProperties
        {
            UserDataFolder = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "RcloneMissionControl",
                "WebView2")
        };
        using (var preferences = Registry.CurrentUser.OpenSubKey(PreferencesKey))
        {
            IncludePrereleases.IsChecked = preferences?.GetValue("IncludePrereleases") as int? == 1;
            AppearanceSelector.SelectedIndex = preferences?.GetValue("Appearance") switch
            {
                "Light" => 1,
                "Dark" => 2,
                _ => 0
            };
        }
        ApplySystemTheme();
        SystemEvents.UserPreferenceChanged += SystemEvents_UserPreferenceChanged;
        Loaded += (_, _) => OverviewNavigation.Focus();
    }

    private async void Window_Loaded(object sender, RoutedEventArgs e)
    {
        await InitializeDesktopAsync();
    }

    private void Window_Closed(object? sender, EventArgs e)
    {
        SystemEvents.UserPreferenceChanged -= SystemEvents_UserPreferenceChanged;
    }

    private void SystemEvents_UserPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
    {
        Dispatcher.BeginInvoke(ApplySystemTheme, DispatcherPriority.Background);
    }

    private void ApplySystemTheme()
    {
        var appearance = (AppearanceSelector.SelectedItem as ComboBoxItem)?.Content as string;
        if (DashboardView.CoreWebView2 is { } core)
        {
            core.Profile.PreferredColorScheme = SystemParameters.HighContrast
                ? CoreWebView2PreferredColorScheme.Auto
                : appearance switch
                {
                    "Light" => CoreWebView2PreferredColorScheme.Light,
                    "Dark" => CoreWebView2PreferredColorScheme.Dark,
                    _ => CoreWebView2PreferredColorScheme.Auto
                };
        }

        var resources = Application.Current.Resources;
        if (SystemParameters.HighContrast)
        {
            resources["WindowBackground"] = SystemColors.WindowBrush;
            resources["NavigationBackground"] = SystemColors.ControlBrush;
            resources["SurfaceBackground"] = SystemColors.WindowBrush;
            resources["SurfaceBorder"] = SystemColors.WindowTextBrush;
            resources["TextPrimary"] = SystemColors.WindowTextBrush;
            resources["TextSecondary"] = SystemColors.WindowTextBrush;
            resources["Accent"] = SystemColors.HighlightBrush;
            resources["NavigationHover"] = SystemColors.HighlightBrush;
            resources["NavigationSelected"] = SystemColors.HighlightBrush;
            return;
        }

        var light = appearance == "Light" || (appearance != "Dark" && IsWindowsLightTheme());
        resources["WindowBackground"] = CreateBrush(light ? "#F3F6FB" : "#0C1424");
        resources["NavigationBackground"] = CreateBrush(light ? "#E9EEF5" : "#101A2B");
        resources["SurfaceBackground"] = CreateBrush(light ? "#FFFFFF" : "#172338");
        resources["SurfaceBorder"] = CreateBrush(light ? "#CBD5E1" : "#34445D");
        resources["TextPrimary"] = CreateBrush(light ? "#172235" : "#EEF3FF");
        resources["TextSecondary"] = CreateBrush(light ? "#526176" : "#AEBED7");
        resources["Accent"] = CreateBrush(light ? "#0067C0" : "#63B8F2");
        resources["NavigationHover"] = CreateBrush(light ? "#DDE6F1" : "#21334D");
        resources["NavigationSelected"] = CreateBrush(light ? "#D6E8FA" : "#1C3954");
    }

    private void AppearanceSelector_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!IsLoaded || AppearanceSelector.SelectedItem is not ComboBoxItem { Content: string appearance })
        {
            return;
        }

        using var preferences = Registry.CurrentUser.CreateSubKey(PreferencesKey);
        preferences.SetValue("Appearance", appearance);
        ApplySystemTheme();
    }

    private static bool IsWindowsLightTheme()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(
                @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return Convert.ToInt32(key?.GetValue("AppsUseLightTheme", 0)) != 0;
        }
        catch (UnauthorizedAccessException)
        {
            return false;
        }
    }

    private static SolidColorBrush CreateBrush(string color) =>
        new((Color)ColorConverter.ConvertFromString(color));

    private async Task InitializeDesktopAsync()
    {
        if (_initializationRunning)
        {
            return;
        }

        _initializationRunning = true;
        StartupOverlay.Visibility = Visibility.Visible;
        StartupProgress.Visibility = Visibility.Visible;
        StartupFailureActions.Visibility = Visibility.Collapsed;
        StartupMessage.Text = "Starting or reconnecting to the localhost service...";
        RetryButton.IsEnabled = false;
        ApiStatusText.Text = "Starting local service";

        try
        {
            await ApiBootstrapper.EnsureReadyAsync(AppContext.BaseDirectory, App.ApiPort);
            StartupMessage.Text = "Loading the operations dashboard...";
            await DashboardView.EnsureCoreWebView2Async();
            ConfigureWebView();
            DashboardView.Source = DashboardUri;
            _webViewReady = true;
            StartupOverlay.Visibility = Visibility.Collapsed;
            ApiStatusText.Text = "Local service connected";
            ApiStatusIndicator.Fill = CreateBrush(SystemParameters.HighContrast ? "#008000" : "#35B67A");
        }
        catch (Exception exception)
        {
            StartupProgress.Visibility = Visibility.Collapsed;
            StartupFailureActions.Visibility = Visibility.Visible;
            StartupMessage.Text = RedactError(exception.Message);
            ApiStatusText.Text = "Service unavailable";
            ApiStatusIndicator.Fill = CreateBrush(SystemParameters.HighContrast ? "#FF0000" : "#D94C58");
            RetryButton.IsEnabled = true;
        }
        finally
        {
            _initializationRunning = false;
        }
    }

    private void ConfigureWebView()
    {
        var core = DashboardView.CoreWebView2;
        ApplySystemTheme();
        core.NavigationStarting += (_, args) =>
        {
            if (!IsLocalDashboardUri(args.Uri))
            {
                args.Cancel = true;
                OpenExternalUri(args.Uri);
            }
        };
        core.NewWindowRequested += (_, args) =>
        {
            args.Handled = true;
            OpenExternalUri(args.Uri);
        };
        core.ProcessFailed += (_, args) =>
        {
            Dispatcher.BeginInvoke(() =>
            {
                StartupOverlay.Visibility = Visibility.Visible;
                StartupProgress.Visibility = Visibility.Collapsed;
                StartupFailureActions.Visibility = Visibility.Visible;
                StartupMessage.Text = $"The embedded browser stopped unexpectedly ({args.ProcessFailedKind}). Retry to reload the dashboard.";
                ApiStatusText.Text = "Dashboard unavailable";
                RetryButton.IsEnabled = true;
            });
        };
        core.NavigationCompleted += (_, args) =>
        {
            if (args.IsSuccess)
            {
                ApiStatusText.Text = "Local service connected";
            }
        };
    }

    private static bool IsLocalDashboardUri(string value) =>
        Uri.TryCreate(value, UriKind.Absolute, out var uri) &&
        uri.Scheme == Uri.UriSchemeHttp &&
        string.Equals(uri.Host, "localhost", StringComparison.OrdinalIgnoreCase) &&
        uri.Port == App.ApiPort;

    private static void OpenExternalUri(string value)
    {
        if (Uri.TryCreate(value, UriKind.Absolute, out var uri) &&
            uri.Scheme is "http" or "https")
        {
            Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
        }
    }

    private static string RedactError(string message)
    {
        var redacted = Regex.Replace(
            message,
            @"(?i)\b(access_token|refresh_token|client_secret|password|token)\b(\s*[=:]\s*)[^\s;,""']+",
            "$1$2[REDACTED]");
        return redacted.Length > 1800 ? redacted[..1800] + "…" : redacted;
    }

    private async void Navigation_Checked(object sender, RoutedEventArgs e)
    {
        if (sender is not RadioButton button || !_webViewReady)
        {
            return;
        }

        var page = button.Tag?.ToString() ?? "Overview";
        PageTitle.Text = page;
        PageSubtitle.Text = page switch
        {
            "Overview" => "Cloud operations and health",
            "Remotes" => "Configured cloud remotes and diagnostics",
            "Logs" => "Rclone events and activity history",
            "Recovery" => "Operator-triggered recovery actions",
            "About" => "Version, contributors, and updates",
            _ => "Local desktop and service preferences"
        };

        AboutPanel.Visibility = page == "About" ? Visibility.Visible : Visibility.Collapsed;
        if (page == "About")
        {
            DashboardView.Visibility = Visibility.Collapsed;
            RecoveryPanel.Visibility = Visibility.Collapsed;
            SettingsPanel.Visibility = Visibility.Collapsed;
            CheckUpdatesButton.Focus();
            return;
        }

        if (page == "Settings")
        {
            DashboardView.Visibility = Visibility.Collapsed;
            RecoveryPanel.Visibility = Visibility.Collapsed;
            SettingsPanel.Visibility = Visibility.Visible;
            OpenBrowserButton.Focus();
            return;
        }

        SettingsPanel.Visibility = Visibility.Collapsed;
        if (page == "Recovery")
        {
            DashboardView.Visibility = Visibility.Collapsed;
            RecoveryPanel.Visibility = Visibility.Visible;
            OpenOAuthRecoveryButton.Focus();
            return;
        }

        RecoveryPanel.Visibility = Visibility.Collapsed;
        DashboardView.Visibility = Visibility.Visible;
        var script = page switch
        {
            "Remotes" => "document.getElementById('remotes-heading')?.scrollIntoView({behavior:'smooth',block:'start'}); document.getElementById('remote-search')?.focus();",
            "Logs" => "document.getElementById('logs-heading')?.scrollIntoView({behavior:'smooth',block:'start'});",
            _ => "window.scrollTo({top:0,behavior:'smooth'});"
        };
        await DashboardView.CoreWebView2.ExecuteScriptAsync(script);
        DashboardView.Focus();
    }

    private void Window_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        var compact = e.NewSize.Width < 850;
        NavigationColumn.Width = new GridLength(compact ? 62 : 224);
        BrandLabel.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        OverviewLabel.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        RemotesLabel.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        LogsLabel.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        RecoveryLabel.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        SettingsLabel.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
        AboutLabel.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Window_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if ((Keyboard.Modifiers & ModifierKeys.Control) != ModifierKeys.Control)
        {
            return;
        }

        var target = e.Key switch
        {
            Key.D1 or Key.NumPad1 => OverviewNavigation,
            Key.D2 or Key.NumPad2 => RemotesNavigation,
            Key.D3 or Key.NumPad3 => LogsNavigation,
            Key.D4 or Key.NumPad4 => RecoveryNavigation,
            Key.D5 or Key.NumPad5 => SettingsNavigation,
            Key.D6 or Key.NumPad6 => AboutNavigation,
            _ => null
        };
        if (target is not null)
        {
            target.IsChecked = true;
            target.Focus();
            e.Handled = true;
        }
    }

    private async void Retry_Click(object sender, RoutedEventArgs e)
    {
        if (_webViewReady)
        {
            DashboardView.CoreWebView2.Navigate(DashboardUri.AbsoluteUri);
            StartupOverlay.Visibility = Visibility.Collapsed;
            return;
        }
        await InitializeDesktopAsync();
    }

    private void DiagnosticsLink_RequestNavigate(object sender, RequestNavigateEventArgs e)
    {
        OpenExternalUri(e.Uri.AbsoluteUri);
        e.Handled = true;
    }

    private void OpenAboutUpdates_Click(object sender, RoutedEventArgs e)
    {
        AboutNavigation.IsChecked = true;
        CheckUpdates_Click(sender, e);
    }

    private void UpdatePreference_Changed(object sender, RoutedEventArgs e)
    {
        if (!IsLoaded)
            return;

        try
        {
            using var preferences = Registry.CurrentUser.CreateSubKey(PreferencesKey);
            preferences.SetValue("IncludePrereleases", IncludePrereleases.IsChecked == true ? 1 : 0);
            ResetUpdateOffer("Preference saved. Check again to see eligible downloads.");
        }
        catch (Exception error) when (error is UnauthorizedAccessException or System.Security.SecurityException or IOException)
        {
            ResetUpdateOffer("Windows could not save your preference. Your selection applies for this session.");
        }
    }

    private void ResetUpdateOffer(string message)
    {
        _updateOffer = null;
        DownloadUpdateButton.Visibility = Visibility.Collapsed;
        UpdateStatus.Text = message;
    }

    private async void CheckUpdates_Click(object sender, RoutedEventArgs e)
    {
        if (!CheckUpdatesButton.IsEnabled)
            return;

        var includePrereleases = IncludePrereleases.IsChecked == true;
        CheckUpdatesButton.IsEnabled = false;
        IncludePrereleases.IsEnabled = false;
        ResetUpdateOffer("Checking GitHub for a Windows installer…");
        try
        {
            var latest = await UpdateChecker.CheckAsync(includePrereleases);
            if (latest is null)
            {
                UpdateStatus.Text = includePrereleases
                    ? "GitHub has no published Windows EXE installer."
                    : "There is no stable Windows EXE installer yet. Enable pre-release downloads to check beta builds.";
            }
            else if (UpdateChecker.CompareVersions(latest.Tag, UpdateChecker.InstalledVersion) <= 0)
            {
                UpdateStatus.Text = $"No newer installer found. Latest eligible version: {latest.Tag}.";
            }
            else
            {
                _updateOffer = latest;
                DownloadUpdateButton.Content = $"Download {latest.Tag} installer";
                DownloadUpdateButton.Visibility = Visibility.Visible;
                UpdateStatus.Text = $"Update available: {latest.Tag}. Close Mission Control before running the installer.";
            }
        }
        catch (Exception error) when (error is HttpRequestException or OperationCanceledException or JsonException or FormatException)
        {
            UpdateStatus.Text = "Could not check GitHub for updates. Check your internet connection and try again.";
        }
        finally
        {
            CheckUpdatesButton.IsEnabled = true;
            IncludePrereleases.IsEnabled = true;
        }
    }

    private void DownloadUpdate_Click(object sender, RoutedEventArgs e)
    {
        if (_updateOffer is { } offer)
            OpenExternalUri(offer.DownloadUrl);
    }
    private void OpenDiagnostics_Click(object sender, RoutedEventArgs e) =>
        OpenExternalUri(new Uri(DashboardUri, "diagnostics").AbsoluteUri);

    private void OpenBrowser_Click(object sender, RoutedEventArgs e) =>
        OpenExternalUri(DashboardUri.AbsoluteUri);

    private async void OpenOAuthRecovery_Click(object sender, RoutedEventArgs e)
    {
        RecoveryPanel.Visibility = Visibility.Collapsed;
        DashboardView.Visibility = Visibility.Visible;
        await DashboardView.CoreWebView2.ExecuteScriptAsync("document.getElementById('oauth-button')?.click();");
        DashboardView.Focus();
    }

    private void OpenLogs_Click(object sender, RoutedEventArgs e) =>
        OpenPath(Path.Combine(AppContext.BaseDirectory, "logs"));

    private void OpenApiLog_Click(object sender, RoutedEventArgs e)
    {
        var logPath = Path.Combine(AppContext.BaseDirectory, "logs", "api-stderr.log");
        if (!File.Exists(logPath))
        {
            logPath = Path.Combine(AppContext.BaseDirectory, "logs", "api-stdout.log");
        }
        OpenPath(File.Exists(logPath) ? logPath : Path.Combine(AppContext.BaseDirectory, "logs"));
    }

    private static void OpenPath(string path)
    {
        if (!File.Exists(path) && !Directory.Exists(path))
        {
            Directory.CreateDirectory(path);
        }
        Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
    }
}
