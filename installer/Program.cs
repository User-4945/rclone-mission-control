using System.Diagnostics;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;

internal static class Program
{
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
                start.ArgumentList.Add("-PreferredRcloneRoot");
                start.ArgumentList.Add(Path.GetFullPath(installDirectory));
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
            if (args is not ["--smoke-test"] and not ["--verify-package", _])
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
