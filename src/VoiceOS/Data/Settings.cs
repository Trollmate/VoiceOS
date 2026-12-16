using System.IO;
using System.Text.Json;
using VoiceOS.Input;
using VoiceOS.Voice;

namespace VoiceOS.Data;

/// <summary>
/// User preferences, persisted as JSON in %APPDATA%\VoiceOS\settings.json.
/// Mirrors the macOS UserDefaults-backed Settings enum.
/// </summary>
public sealed class Settings
{
    /// <summary>
    /// The dictation shortcut, as text: "Ctrl+Alt+Space". The same spelling as
    /// the Linux app. Older versions saved a push-to-talk key under "Hotkey"
    /// instead; that value is simply no longer read, so they start on the default.
    /// </summary>
    public string Shortcut { get; set; } = KeyCombination.Default.SettingsName;
    public string Language { get; set; } = "auto";
    public string Model { get; set; } = "ggml-large-v3-turbo.bin";

    /// <summary>
    /// WASAPI endpoint id of the chosen microphone. Empty means "use whatever
    /// Windows considers the default", which is what most people want.
    /// </summary>
    public string InputDeviceId { get; set; } = "";

    /// <summary>
    /// The voice is running and can speak. Off until the voice has been
    /// downloaded; the download switches it on.
    /// </summary>
    public bool VoiceEnabled { get; set; }

    /// <summary>Kokoro voice id, one of <see cref="VoiceProtocol.Voices"/>.</summary>
    public string VoiceName { get; set; } = VoiceProtocol.DefaultVoice;

    /// <summary>Speaking pace, 0.7 to 1.8.</summary>
    public double VoiceSpeed { get; set; } = VoiceProtocol.DefaultSpeed;

    /// <summary>Read the AI's replies aloud (Claude Code, through its hook). The app's own buttons speak regardless.</summary>
    public bool SpeakReplies { get; set; } = true;

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        Converters = { new System.Text.Json.Serialization.JsonStringEnumConverter() }
    };

    public static string AppDataDirectory
    {
        get
        {
            var dir = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "VoiceOS");
            Directory.CreateDirectory(dir);
            return dir;
        }
    }

    private static string FilePath => Path.Combine(AppDataDirectory, "settings.json");

    private static Settings? _current;

    /// <summary>The shared instance. Loaded from disk on first access.</summary>
    public static Settings Current => _current ??= Load();

    public static Settings Load(string? path = null)
    {
        path ??= FilePath;
        try
        {
            if (File.Exists(path))
            {
                var loaded = JsonSerializer.Deserialize<Settings>(File.ReadAllText(path), JsonOptions);
                if (loaded != null)
                {
                    // Anything unreadable or not allowed falls back to the default.
                    loaded.Shortcut = KeyCombination.Parse(loaded.Shortcut).SettingsName;
                    if (string.IsNullOrWhiteSpace(loaded.Language)) loaded.Language = "auto";
                    if (string.IsNullOrWhiteSpace(loaded.Model)) loaded.Model = "ggml-large-v3-turbo.bin";
                    loaded.InputDeviceId ??= "";
                    loaded.VoiceName = VoiceProtocol.KnownVoice(loaded.VoiceName);
                    loaded.VoiceSpeed = VoiceProtocol.ClampSpeed(loaded.VoiceSpeed);
                    return loaded;
                }
            }
        }
        catch (Exception ex)
        {
            Log.Write($"Settings load failed, using defaults: {ex.Message}");
        }
        return new Settings();
    }

    public void Save(string? path = null)
    {
        path ??= FilePath;
        try
        {
            File.WriteAllText(path, JsonSerializer.Serialize(this, JsonOptions));
        }
        catch (Exception ex)
        {
            Log.Write($"Settings save failed: {ex.Message}");
        }
    }
}
