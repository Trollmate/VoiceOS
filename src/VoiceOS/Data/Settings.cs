using System.IO;
using System.Text.Json;
using VoiceOS.Input;

namespace VoiceOS.Data;

/// <summary>
/// User preferences, persisted as JSON in %APPDATA%\VoiceOS\settings.json.
/// Mirrors the macOS UserDefaults-backed Settings enum.
/// </summary>
public sealed class Settings
{
    public HotkeyChoice Hotkey { get; set; } = HotkeyChoice.RightAlt;
    public string Language { get; set; } = "auto";
    public string Model { get; set; } = "ggml-large-v3-turbo.bin";

    /// <summary>
    /// WASAPI endpoint id of the chosen microphone. Empty means "use whatever
    /// Windows considers the default", which is what most people want.
    /// </summary>
    public string InputDeviceId { get; set; } = "";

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
                    // Guard against an out-of-range enum written by an older build.
                    if (!Enum.IsDefined(loaded.Hotkey)) loaded.Hotkey = HotkeyChoice.RightAlt;
                    if (string.IsNullOrWhiteSpace(loaded.Language)) loaded.Language = "auto";
                    if (string.IsNullOrWhiteSpace(loaded.Model)) loaded.Model = "ggml-large-v3-turbo.bin";
                    loaded.InputDeviceId ??= "";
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
