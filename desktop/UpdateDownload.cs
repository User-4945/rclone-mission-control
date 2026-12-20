using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;

namespace MissionControl.Desktop;

internal static class UpdateDownload
{
    private static readonly HttpClient Client = new();
    internal sealed record Transfer(long Received, long Total, double BytesPerSecond)
    {
        internal double Percent => 100d * Received / Total;
        internal TimeSpan Remaining => TimeSpan.FromSeconds((Total - Received) / Math.Max(1, BytesPerSecond));
    }

    internal static string InstallerPath(string directory, UpdateChecker.UpdateOffer offer) =>
        Path.Combine(directory, Path.GetFileName(new Uri(offer.DownloadUrl).LocalPath));

    private static void ApplyInternetZoneMarker(string path)
    {
        // Keep Windows Attachment Manager and SmartScreen in the execution path even
        // though HttpClient, unlike a browser, does not create this marker for us.
        File.WriteAllText(path + ":Zone.Identifier", "[ZoneTransfer]\r\nZoneId=3\r\n");
    }

    // Hold this handle until the installer has started so the checked file cannot be replaced.
    internal static async Task<FileStream> OpenVerifiedAsync(string path, UpdateChecker.UpdateOffer offer, CancellationToken token)
    {
        var stream = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        try
        {
            if (stream.Length != offer.Size)
                throw new InvalidDataException("Installer size differs from the GitHub release.");
            var hash = Convert.ToHexString(await SHA256.HashDataAsync(stream, token));
            if (!string.Equals("sha256:" + hash, offer.Digest, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("Installer SHA-256 differs from the GitHub release.");
            return stream;
        }
        catch
        {
            stream.Dispose();
            throw;
        }
    }

    internal static async Task<string> FetchAsync(UpdateChecker.UpdateOffer offer, string directory,
        IProgress<Transfer> progress, CancellationToken token, HttpClient? client = null)
    {
        if (offer.Digest is not { Length: 71 } digest || !digest.StartsWith("sha256:", StringComparison.OrdinalIgnoreCase)
            || !digest[7..].All(Uri.IsHexDigit))
            throw new InvalidDataException("GitHub did not supply a valid installer SHA-256. Review the release on GitHub.");
        Directory.CreateDirectory(directory);
        var path = InstallerPath(directory, offer);
        if (File.Exists(path))
        {
            try
            {
                using var cached = await OpenVerifiedAsync(path, offer, token);
                ApplyInternetZoneMarker(path);
                return path;
            }
            catch (InvalidDataException) { /* Replace the damaged cache after verifying a new download. */ }
        }

        var temporary = path + "." + Guid.NewGuid().ToString("N") + ".partial";
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
        deadline.CancelAfter(TimeSpan.FromMinutes(15));
        try
        {
            using var response = await (client ?? Client).GetAsync(offer.DownloadUrl,
                HttpCompletionOption.ResponseHeadersRead, deadline.Token);
            response.EnsureSuccessStatusCode();
            using var source = await response.Content.ReadAsStreamAsync(deadline.Token);
            var clock = Stopwatch.StartNew();
            var lastReport = TimeSpan.Zero;
            var buffer = new byte[81920];
            long received = 0;
            using (var output = File.Open(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                int count;
                while ((count = await source.ReadAsync(buffer, deadline.Token)) > 0)
                {
                    received += count;
                    if (received > offer.Size) throw new InvalidDataException("Installer exceeds the published size.");
                    await output.WriteAsync(buffer.AsMemory(0, count), deadline.Token);
                    if (clock.Elapsed - lastReport >= TimeSpan.FromMilliseconds(250) || received == offer.Size)
                    {
                        lastReport = clock.Elapsed;
                        progress.Report(new Transfer(received, offer.Size, received / Math.Max(.001, lastReport.TotalSeconds)));
                    }
                }
            }
            using (await OpenVerifiedAsync(temporary, offer, deadline.Token)) { }
            File.Move(temporary, path, overwrite: true);
            try { ApplyInternetZoneMarker(path); }
            catch
            {
                File.Delete(path);
                throw;
            }
            return path;
        }
        finally { File.Delete(temporary); }
    }
}
