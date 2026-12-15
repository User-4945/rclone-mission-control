using System.Windows;

namespace MissionControl.Desktop;

public partial class App : Application
{
    public static int ApiPort { get; private set; } = 8080;

    protected override async void OnStartup(StartupEventArgs e)
    {
        ApiPort = ApiBootstrapper.GetPort(e.Args);
        if (e.Args.Contains("--api-check", StringComparer.OrdinalIgnoreCase))
        {
            ShutdownMode = ShutdownMode.OnExplicitShutdown;
            try
            {
                await ApiBootstrapper.EnsureReadyAsync(AppContext.BaseDirectory, ApiPort);
                Environment.ExitCode = 0;
            }
            catch
            {
                Environment.ExitCode = 1;
            }
            finally
            {
                Shutdown();
            }

            return;
        }

        base.OnStartup(e);
    }
}

