using MissionControl.Desktop;
using System.Net;
using System.Security.Cryptography;

static void Require(bool condition, string message)
{
    if (!condition) throw new InvalidOperationException(message);
}

var bytes = "verified installer fixture"u8.ToArray();
var digest = "sha256:" + Convert.ToHexString(SHA256.HashData(bytes));
var tag = "v0.1.9-alpha.1";
var name = $"Rclone-Mission-Control-{tag}-Setup.exe";
var url = $"{UpdateChecker.Repository}/releases/download/{tag}/{name}";
var release = new UpdateChecker.Release(tag, false, true,
    [new UpdateChecker.Asset(name, "uploaded", bytes.Length, url, digest)], "Fixture notes");

Require(UpdateChecker.FindNewest([release], UpdateChecker.ReleaseChannel.Stable) is null,
    "Stable update checks must not select an alpha release.");
var alpha = UpdateChecker.FindNewest([release], UpdateChecker.ReleaseChannel.Alpha);
Require(alpha?.Tag == tag && alpha.DownloadUrl == url && alpha.Digest == digest,
    "The alpha channel did not select the exact official installer asset.");
Require(UpdateChecker.CompareVersions("v0.1.9", "v0.1.9-alpha") > 0 &&
        UpdateChecker.CompareVersions("v0.1.9-alpha.2", "v0.1.9-alpha.1") > 0,
    "Semantic-version precedence is incorrect.");

var temporary = Path.Combine(Path.GetTempPath(), "MissionControl-UpdateTests-" + Guid.NewGuid().ToString("N"));
Directory.CreateDirectory(temporary);
try
{
    using var client = new HttpClient(new FixtureHandler(bytes));
    var progress = new Progress<UpdateDownload.Transfer>();
    var path = await UpdateDownload.FetchAsync(alpha!, temporary, progress, CancellationToken.None, client);
    Require(File.ReadAllBytes(path).SequenceEqual(bytes), "The verified installer bytes were not persisted exactly.");
    Require(File.ReadAllText(path + ":Zone.Identifier").Contains("ZoneId=3", StringComparison.Ordinal),
        "The downloaded installer is missing its Windows Internet zone marker.");
    using (await UpdateDownload.OpenVerifiedAsync(path, alpha!, CancellationToken.None)) { }

    var invalidDigest = alpha! with { Digest = "sha256:" + new string('0', 64) };
    var rejected = false;
    try { _ = await UpdateDownload.FetchAsync(invalidDigest, temporary, progress, CancellationToken.None, client); }
    catch (InvalidDataException) { rejected = true; }
    Require(rejected, "A mismatched installer digest was accepted.");
}
finally
{
    Directory.Delete(temporary, recursive: true);
}

Console.WriteLine("PASS: update channel selection, official asset matching, SHA-256 verification and SmartScreen zone marking.");

file sealed class FixtureHandler(byte[] content) : HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var response = new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new ByteArrayContent(content)
        };
        response.Content.Headers.ContentLength = content.Length;
        return Task.FromResult(response);
    }
}
