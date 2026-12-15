using System.Diagnostics;
using System.IO.Compression;
using System.Reflection;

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
            if (args is not ["--smoke-test"])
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
