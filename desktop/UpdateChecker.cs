using System.Net.Http;
using System.Net.Http.Json;
using System.Reflection;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace MissionControl.Desktop;

internal static class UpdateChecker
{
    internal const string Repository = "https://github.com/User-4945/rclone-mission-control";
    private const string ReleasesApi = "https://api.github.com/repos/User-4945/rclone-mission-control/releases";
    private static readonly HttpClient Client = new() { Timeout = TimeSpan.FromSeconds(12) };

    internal static string InstalledVersion =>
        typeof(UpdateChecker).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?
            .InformationalVersion.Split('+')[0] ?? "unknown";

    static UpdateChecker()
    {
        Client.DefaultRequestHeaders.UserAgent.ParseAdd("RcloneMissionControl");
        Client.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
    }

    internal static async Task<UpdateOffer?> CheckAsync(ReleaseChannel channel)
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        UpdateOffer? newest = null;
        for (var page = 1; ; page++)
        {
            var releases = await Client.GetFromJsonAsync<Release[]>(
                $"{ReleasesApi}?per_page=100&page={page}", deadline.Token) ?? [];
            var candidate = FindNewest(releases, channel);
            if (candidate is not null && (newest is null || CompareVersions(candidate.Tag, newest.Tag) > 0))
                newest = candidate;
            if (releases.Length < 100)
                return newest;
        }
    }

    internal static UpdateOffer? FindNewest(IEnumerable<Release> releases, ReleaseChannel channel)
    {
        UpdateOffer? newest = null;
        foreach (var release in releases)
        {
            if (release.Draft || !TryParseVersion(release.Tag, out _, out var suffix) ||
                !IsEligible(channel, release.Prerelease, suffix))
                continue;

            var expectedName = $"Rclone-Mission-Control-{release.Tag}-Setup.exe";
            var asset = release.Assets?.FirstOrDefault(item =>
                item.State == "uploaded" && item.Size > 0 &&
                string.Equals(item.Name, expectedName, StringComparison.OrdinalIgnoreCase) &&
                string.Equals(item.Url, $"{Repository}/releases/download/{release.Tag}/{item.Name}",
                    StringComparison.Ordinal));
            if (asset is null || (newest is not null && CompareVersions(release.Tag, newest.Tag) <= 0))
                continue;

            newest = new UpdateOffer(release.Tag, asset.Url, asset.Size, asset.Digest, release.Body ?? "");
        }

        return newest;
    }

    internal static int CompareVersions(string left, string right)
    {
        if (!TryParseVersion(left, out var leftCore, out var leftSuffix) ||
            !TryParseVersion(right, out var rightCore, out var rightSuffix))
            throw new FormatException("Expected a Mission Control semantic version.");

        var core = leftCore.CompareTo(rightCore);
        if (core != 0)
            return core;
        if (leftSuffix.Length == 0 || rightSuffix.Length == 0)
            return rightSuffix.Length.CompareTo(leftSuffix.Length);

        var leftParts = leftSuffix.Split('.');
        var rightParts = rightSuffix.Split('.');
        for (var i = 0; i < Math.Min(leftParts.Length, rightParts.Length); i++)
        {
            var leftPart = leftParts[i];
            var rightPart = rightParts[i];
            var leftNumeric = leftPart.All(char.IsAsciiDigit);
            var rightNumeric = rightPart.All(char.IsAsciiDigit);
            var order = (leftNumeric, rightNumeric) switch
            {
                (true, true) => leftPart.Length != rightPart.Length
                    ? leftPart.Length.CompareTo(rightPart.Length)
                    : string.CompareOrdinal(leftPart, rightPart),
                (true, false) => -1,
                (false, true) => 1,
                _ => string.CompareOrdinal(leftPart, rightPart)
            };
            if (order != 0)
                return order;
        }
        return leftParts.Length.CompareTo(rightParts.Length);
    }

    private static bool TryParseVersion(string? input, out Version core, out string suffix)
    {
        var match = Regex.Match(input ?? "",
            @"\Av?(?<core>(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))(?<suffix>-(?:[0-9A-Za-z-]+\.)*[0-9A-Za-z-]+)?\z");
        suffix = match.Groups["suffix"].Success ? match.Groups["suffix"].Value[1..] : "";
        var validCore = Version.TryParse(match.Groups["core"].Value, out var parsed);
        core = parsed ?? new Version();
        return validCore && suffix.Split('.').All(part =>
            part.Length <= 1 || part[0] != '0' || !part.All(char.IsAsciiDigit));
    }

    internal enum ReleaseChannel { Stable, Beta, Alpha }

    private static bool IsEligible(ReleaseChannel channel, bool prerelease, string suffix)
    {
        if (suffix.Length == 0) return !prerelease;
        return suffix.Split('.', '-')[0] switch
        {
            "beta" or "rc" => channel is ReleaseChannel.Beta or ReleaseChannel.Alpha,
            "alpha" or "preview" => channel == ReleaseChannel.Alpha,
            _ => false
        };
    }

    internal sealed record UpdateOffer(string Tag, string DownloadUrl, long Size, string? Digest, string Notes);

    internal sealed record Release(
        [property: JsonPropertyName("tag_name")] string Tag,
        [property: JsonPropertyName("draft")] bool Draft,
        [property: JsonPropertyName("prerelease")] bool Prerelease,
        [property: JsonPropertyName("assets")] Asset[]? Assets,
        [property: JsonPropertyName("body")] string? Body = null);

    internal sealed record Asset(
        [property: JsonPropertyName("name")] string Name,
        [property: JsonPropertyName("state")] string State,
        [property: JsonPropertyName("size")] long Size,
        [property: JsonPropertyName("browser_download_url")] string Url,
        [property: JsonPropertyName("digest")] string? Digest = null);
}
