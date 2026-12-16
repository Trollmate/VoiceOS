using System.Globalization;
using System.Text.Json;
using VoiceOS.Data;

namespace VoiceOS.Voice;

/// <summary>Who asked for something to be said. Muting silences only the assistant.</summary>
public enum VoiceSource
{
    /// <summary>The user pressed a button: always spoken, even with replies muted.</summary>
    User,

    /// <summary>An AI's reply, handed over by the Claude Code hook.</summary>
    Assistant
}

public sealed record VoiceChoice(string Id, string Label);

/// <summary>What the voice program says it is doing: idle, loading, generating, speaking, unavailable or failed.</summary>
public sealed record VoiceStatus(string State, string? Detail, bool Muted);

public enum DownloadLineKind { Progress, Done, Error }

/// <summary>One line of <c>voiceos-speak download</c> output.</summary>
public sealed record DownloadLine(DownloadLineKind Kind, long Done = 0, long Total = 0, string Message = "")
{
    public double Fraction => Total > 0 ? Math.Clamp((double)Done / Total, 0, 1) : 0;
}

/// <summary>
/// The pure half of talking to voiceos-speak.exe: the command lines it is
/// started with, the one-line JSON messages it understands, and the replies
/// and download progress it prints. Kept apart from the process and socket
/// handling in <see cref="VoiceService"/> so all of it can be tested without
/// the program being there.
///
/// The program itself is Rust and lives in the speak/ folder of the linux
/// branch; its protocol.rs is the other end of everything here.
/// </summary>
public static class VoiceProtocol
{
    /// <summary>Fixed, so the Claude Code hook finds the voice without being told where.</summary>
    public const int Port = 47811;

    public const string DefaultVoice = "af_heart";
    public const double DefaultSpeed = 1.1;
    public const double MinSpeed = 0.7;
    public const double MaxSpeed = 1.8;

    /// <summary>
    /// The voices the download includes. The letter pairs are Kokoro's naming:
    /// a/b for American or British, f/m for the voice's character.
    /// </summary>
    public static readonly VoiceChoice[] Voices =
    [
        new("af_heart", "Heart — American, warm"),
        new("af_bella", "Bella — American, bright"),
        new("am_michael", "Michael — American, low"),
        new("am_adam", "Adam — American, deep"),
        new("bf_emma", "Emma — British"),
        new("bm_george", "George — British, low")
    ];

    /// <summary>A voice the download actually has; anything else falls back to the default.</summary>
    public static string KnownVoice(string? id) =>
        Voices.Any(v => v.Id == id) ? id! : DefaultVoice;

    /// <summary>In range and in tenths, so a slider's 1.1000000001 never reaches the wire.</summary>
    public static double ClampSpeed(double speed) =>
        double.IsFinite(speed) ? Math.Round(Math.Clamp(speed, MinSpeed, MaxSpeed), 1) : DefaultSpeed;

    /// <summary>
    /// "Muted" silences the AI's replies only; buttons in the app still speak.
    /// Replies are heard when the voice is on and reading them is wanted.
    /// </summary>
    public static bool IsMuted(Settings settings) => !(settings.VoiceEnabled && settings.SpeakReplies);

    /// <summary>
    /// Arguments for the resident voice. Numbers are written the invariant way:
    /// on a German Windows 1.1 would otherwise become "1,1", which the program
    /// cannot read and would silently replace with its default.
    /// </summary>
    public static IReadOnlyList<string> ServeArguments(string modelDirectory, Settings settings)
    {
        var arguments = new List<string>
        {
            "serve",
            "--model-dir", modelDirectory,
            "--voice", KnownVoice(settings.VoiceName),
            "--speed", FormatSpeed(settings.VoiceSpeed)
        };
        if (IsMuted(settings)) arguments.Add("--muted");

        // The program exits when this pipe closes, so it goes with the app
        // however the app goes - including a crash or being killed by setup.
        arguments.Add("--exit-with-stdin");
        return arguments;
    }

    public static string FormatSpeed(double speed) =>
        ClampSpeed(speed).ToString("0.0", CultureInfo.InvariantCulture);

    // --- Messages ---------------------------------------------------------
    // One JSON object per line. The serializer escapes line breaks inside the
    // text, so a multi-line reply still travels as a single line.

    public static string Speak(string text, VoiceSource source) =>
        JsonSerializer.Serialize(new
        {
            cmd = "speak",
            text,
            source = source == VoiceSource.Assistant ? "assistant" : "user"
        });

    public static string Stop() => """{"cmd":"stop"}""";

    public static string Status() => """{"cmd":"status"}""";

    public static string Config(Settings settings) =>
        JsonSerializer.Serialize(new
        {
            cmd = "config",
            voice = KnownVoice(settings.VoiceName),
            speed = ClampSpeed(settings.VoiceSpeed),
            muted = IsMuted(settings)
        });

    /// <summary>The program's one-line answer, or null for anything that is not one.</summary>
    public static VoiceStatus? ParseReply(string? line)
    {
        if (string.IsNullOrWhiteSpace(line)) return null;
        try
        {
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            if (!root.TryGetProperty("state", out var state) || state.ValueKind != JsonValueKind.String) return null;

            var detail = root.TryGetProperty("detail", out var d) && d.ValueKind == JsonValueKind.String
                ? d.GetString()
                : null;
            var muted = root.TryGetProperty("muted", out var m) && m.ValueKind == JsonValueKind.True;
            return new VoiceStatus(state.GetString()!, detail, muted);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>
    /// Reads one line of download output: "progress DONE TOTAL", "done", or
    /// "error MESSAGE". Anything else is not ours and comes back null.
    /// </summary>
    public static DownloadLine? ParseDownloadLine(string? line)
    {
        if (string.IsNullOrWhiteSpace(line)) return null;
        var text = line.Trim();

        if (text == "done") return new DownloadLine(DownloadLineKind.Done);

        if (text == "error" || text.StartsWith("error ", StringComparison.Ordinal))
        {
            var message = text["error".Length..].Trim();
            return new DownloadLine(DownloadLineKind.Error,
                Message: message.Length > 0 ? message : "The download failed.");
        }

        var parts = text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 3 && parts[0] == "progress" &&
            long.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out var done) &&
            long.TryParse(parts[2], NumberStyles.None, CultureInfo.InvariantCulture, out var total))
        {
            return new DownloadLine(DownloadLineKind.Progress, done, total);
        }

        return null;
    }
}
