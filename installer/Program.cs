using System.Diagnostics;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;

internal static class Program
{
    private sealed record UpgradeContext(string InstallDirectory, string RcloneDirectory);

    private static UpgradeContext ResolveUpgradeContext(string installDirectory)
    {
        var existingInstall = Path.GetFullPath(installDirectory);
        var settingsPath = Path.Combine(existingInstall, "settings.json");
        if (!File.Exists(Path.Combine(existingInstall, "mission-control-install.json")) ||
            !File.Exists(settingsPath))
            throw new InvalidOperationException("The existing Mission Control installation could not be verified.");
        using var settings = JsonDocument.Parse(File.ReadAllText(settingsPath));
        if (!settings.RootElement.TryGetProperty("rcloneExecutable", out var executableProperty) ||
            executableProperty.ValueKind != JsonValueKind.String ||
            string.IsNullOrWhiteSpace(executableProperty.GetString()))
            throw new InvalidOperationException("The saved Rclone executable path is missing from settings.json.");
        var rcloneExecutable = executableProperty.GetString()!;
        if (!Path.IsPathRooted(rcloneExecutable))
            rcloneExecutable = Path.GetFullPath(rcloneExecutable, existingInstall);
        if (!File.Exists(rcloneExecutable) ||
            !string.Equals(Path.GetFileName(rcloneExecutable), "rclone.exe", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException("The saved external Rclone executable could not be found.");
        return new UpgradeContext(existingInstall, Path.GetDirectoryName(rcloneExecutable)!);
    }

    [STAThread]
    private static int Main(string[] args)
    {
        var root = Directory.CreateTempSubdirectory("MissionControlSetup-").FullName;
        try
        {
            using var package = Assembly.GetExecutingAssembly()
                .GetManifestResourceStream("MissionControlPackage.zip")
                ?? throw new InvalidOperationException("The embedded setup package is missing.");
            if (args is ["--verify-package", var expectedHash])
            {
                var actualHash = Convert.ToHexString(SHA256.HashData(package));
                return string.Equals(actualHash, expectedHash, StringComparison.OrdinalIgnoreCase) ? 0 : 1;
            }
            if (args is ["--verify-upgrade-from", var existingDirectory])
            {
                _ = ResolveUpgradeContext(existingDirectory);
                return 0;
            }
            using var archive = new ZipArchive(package);
            archive.ExtractToDirectory(root);
            var start = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                    "System32", "WindowsPowerShell", "v1.0", "powershell.exe"),
                WorkingDirectory = root,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            foreach (var argument in new[] { "-NoLogo", "-NoProfile", "-STA", "-ExecutionPolicy",
                         "Bypass", "-File", Path.Combine(root, "MissionControlSetup.ps1"), "-SourcePath", root })
            {
                start.ArgumentList.Add(argument);
            }
            if (args is ["--upgrade-from", var installDirectory])
            {
                var upgrade = ResolveUpgradeContext(installDirectory);
                start.ArgumentList.Add("-PreferredRcloneRoot");
                start.ArgumentList.Add(upgrade.RcloneDirectory);
                start.ArgumentList.Add("-ApplicationDirectory");
                start.ArgumentList.Add(upgrade.InstallDirectory);
            }
            if (args is ["--test-install", var fixture, var programs])
            {
                start.ArgumentList.Add("-PreferredRcloneRoot");
                start.ArgumentList.Add(Path.GetFullPath(fixture));
                start.ArgumentList.Add("-StartMenuProgramsPath");
                start.ArgumentList.Add(Path.GetFullPath(programs));
            }
            if (args is ["--smoke-test"])
            {
                start.ArgumentList.Add("-UiSmokeTest");
            }

            using var setup = Process.Start(start)
                ?? throw new InvalidOperationException("Windows PowerShell could not start setup.");
            setup.WaitForExit();
            if (setup.ExitCode != 0)
            {
                throw new InvalidOperationException($"Setup exited with code {setup.ExitCode}.");
            }

            return 0;
        }
        catch (Exception error)
        {
            if (args is not ["--smoke-test"] and not ["--verify-package", _] and
                not ["--verify-upgrade-from", _])
                MessageBox.Show(error.Message, "Rclone Mission Control Setup",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
        finally
        {
            try { Directory.Delete(root, recursive: true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
