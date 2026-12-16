using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Text.Json;

namespace VoiceOS.Setup;

public sealed record UpdateInfo(Version Version, string SetupUrl, long Bytes, string Sha256, string PageUrl);

/// <summary>
/// Looks for a newer release on GitHub and fetches its installer. The installer
/// (Inno Setup) does the actual update; it is verified against the SHA-256
/// digest GitHub records for the release asset before it is run.
/// </summary>
public static class Updater
{
    /// <summary>The public repository releases are published to (the source repository is private).</summary>
    public const string Repository = "Trollmate/VoiceOS-releases";

    public static Version CurrentVersion =>
        Assembly.GetExecutingAssembly().GetName().Version is { } v ? new Version(v.Major, v.Minor, v.Build) : new Version(0, 0, 0);

    /// <summary>The newer release, or null when this copy is current.</summary>
    public static async Task<UpdateInfo?> CheckAsync(CancellationToken ct = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get,
            $"https://api.github.com/repos/{Repository}/releases/latest");
        request.Headers.Accept.ParseAdd("application/vnd.github+json");

        using var response = await Downloads.Http.SendAsync(request, ct).ConfigureAwait(false);
        if (response.StatusCode == System.Net.HttpStatusCode.NotFound) return null; // no release yet
        response.EnsureSuccessStatusCode();

        var json = await response.Content.ReadAsStringAsync(ct).ConfigureAwait(false);
        return Parse(json, CurrentVersion);
    }

    /// <summary>Reads a GitHub "latest release" response. Public for the tests.</summary>
    public static UpdateInfo? Parse(string json, Version current)
    {
        using var doc = JsonDocument.Parse(json);
        var root = doc.RootElement;

        if (!TryParseVersion(root.GetProperty("tag_name").GetString(), out var latest) || latest <= current)
            return null;

        foreach (var asset in root.GetProperty("assets").EnumerateArray())
        {
            var name = asset.GetProperty("name").GetString() ?? "";
            if (!name.EndsWith("-setup.exe", StringComparison.OrdinalIgnoreCase)) continue;

            // No digest means nothing to verify against, and an unverified installer is not run.
            var digest = asset.TryGetProperty("digest", out var d) ? d.GetString() : null;
            if (digest == null || !digest.StartsWith("sha256:")) return null;

            return new UpdateInfo(latest,
                asset.GetProperty("browser_download_url").GetString()!,
                asset.GetProperty("size").GetInt64(),
                digest["sha256:".Length..],
                root.GetProperty("html_url").GetString() ?? "");
        }
        return null;
    }

    public static bool TryParseVersion(string? tag, out Version version)
    {
        version = new Version(0, 0, 0);
        if (string.IsNullOrWhiteSpace(tag)) return false;
        var text = tag.TrimStart('v', 'V').Split('-', '+')[0];
        if (!Version.TryParse(text, out var parsed)) return false;
        version = new Version(parsed.Major, parsed.Minor, Math.Max(0, parsed.Build));
        return true;
    }

    /// <summary>Downloads and verifies the installer; returns its path.</summary>
    public static async Task<string> DownloadAsync(UpdateInfo update, IProgress<double>? progress, CancellationToken ct = default)
    {
        var path = Path.Combine(Path.GetTempPath(), $"VoiceOS-{update.Version}-setup.exe");
        await Downloads.DownloadVerifiedAsync(update.SetupUrl, path, update.Bytes, update.Sha256, progress, ct)
            .ConfigureAwait(false);
        return path;
    }
}
