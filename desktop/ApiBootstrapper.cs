using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;

namespace MissionControl.Desktop;

internal static class ApiBootstrapper
{
    private static readonly TimeSpan StartupTimeout = TimeSpan.FromMinutes(3);

    public static int GetPort(IReadOnlyList<string> arguments)
    {
        for (var index = 0; index < arguments.Count - 1; index++)
        {
            if (string.Equals(arguments[index], "--port", StringComparison.OrdinalIgnoreCase) &&
                int.TryParse(arguments[index + 1], out var port) &&
                port is >= 1024 and <= 65535)
            {
                return port;
            }
        }
        return 8080;
    }

    public static async Task EnsureReadyAsync(string installRoot, int port)
    {
        var script = Path.Combine(installRoot, "Start-MissionControl.ps1");
        if (!File.Exists(script))
        {
            throw new FileNotFoundException("The Mission Control API launcher is missing.", script);
        }

        var powershell = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.Windows),
            "System32",
            "WindowsPowerShell",
            "v1.0",
            "powershell.exe");
        if (!File.Exists(powershell))
        {
            throw new FileNotFoundException("Windows PowerShell 5.1 could not be found.", powershell);
        }

        var startInfo = new ProcessStartInfo
        {
            FileName = powershell,
            WorkingDirectory = installRoot,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };
        startInfo.ArgumentList.Add("-NoLogo");
        startInfo.ArgumentList.Add("-NoProfile");
        startInfo.ArgumentList.Add("-ExecutionPolicy");
        startInfo.ArgumentList.Add("Bypass");
        startInfo.ArgumentList.Add("-File");
        startInfo.ArgumentList.Add(script);
        startInfo.ArgumentList.Add("-NoBrowser");
        startInfo.ArgumentList.Add("-Port");
        startInfo.ArgumentList.Add(port.ToString(System.Globalization.CultureInfo.InvariantCulture));

        using var process = new Process { StartInfo = startInfo };
        if (!process.Start())
        {
            throw new InvalidOperationException("Windows PowerShell could not start the localhost service.");
        }

        var stdoutTask = process.StandardOutput.ReadToEndAsync();
        var stderrTask = process.StandardError.ReadToEndAsync();
        using var timeout = new CancellationTokenSource(StartupTimeout);
        try
        {
            await process.WaitForExitAsync(timeout.Token);
        }
        catch (OperationCanceledException)
        {
            try
            {
                process.Kill(entireProcessTree: true);
            }
            catch (InvalidOperationException)
            {
            }
            throw new TimeoutException("The localhost service did not finish starting within three minutes.");
        }

        // The API child can inherit the bootstrapper's pipe handles. Its
        // lifetime must not keep the desktop waiting for end of stream.
        if (process.ExitCode == 0)
        {
            return;
        }

        var stdout = await ReadDiagnosticsAsync(stdoutTask);
        var stderr = await ReadDiagnosticsAsync(stderrTask);
        if (process.ExitCode != 0)
        {
            var details = string.Join(
                Environment.NewLine,
                new[] { stderr, stdout }
                    .Where(text => !string.IsNullOrWhiteSpace(text))
                    .SelectMany(text => text.Split(Environment.NewLine, StringSplitOptions.RemoveEmptyEntries))
                    .TakeLast(20));
            if (string.IsNullOrWhiteSpace(details))
            {
                details = $"The API launcher exited with code {process.ExitCode}.";
            }
            throw new InvalidOperationException(Redact(details));
        }
    }

    private static async Task<string> ReadDiagnosticsAsync(Task<string> output)
    {
        try
        {
            return await output.WaitAsync(TimeSpan.FromSeconds(1));
        }
        catch (TimeoutException)
        {
            return string.Empty;
        }
    }

    private static string Redact(string text)
    {
        var redacted = Regex.Replace(
            text,
            @"(?i)\b(access_token|refresh_token|client_secret|password|token)\b(\s*[=:]\s*)[^\s;,""']+",
            "$1$2[REDACTED]");
        return redacted.Length > 2400 ? redacted[^2400..] : redacted;
    }
}
