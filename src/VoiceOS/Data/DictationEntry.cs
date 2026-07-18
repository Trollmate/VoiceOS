using System.Text.Json.Serialization;

namespace VoiceOS.Data;

/// <summary>One completed dictation. Same shape as the macOS DictationEntry.</summary>
public sealed class DictationEntry
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Text { get; set; } = string.Empty;
    public DateTime Date { get; set; } = DateTime.Now;
    public string AppName { get; set; } = "Unknown";
    public int WordCount { get; set; }
    public double Duration { get; set; }

    public DictationEntry() { }

    public DictationEntry(string text, string appName, double duration)
    {
        Text = text;
        AppName = appName;
        Duration = duration;
        WordCount = CountWords(text);
    }

    public static int CountWords(string text) =>
        text.Split([' ', '\n', '\r', '\t'], StringSplitOptions.RemoveEmptyEntries).Length;

    [JsonIgnore]
    public string RelativeDate
    {
        get
        {
            var delta = DateTime.Now - Date;
            if (delta.TotalMinutes < 1) return "just now";
            if (delta.TotalHours < 1) return $"{(int)delta.TotalMinutes}m ago";
            if (delta.TotalDays < 1) return $"{(int)delta.TotalHours}h ago";
            if (delta.TotalDays < 7) return $"{(int)delta.TotalDays}d ago";
            return Date.ToString("d MMM yyyy");
        }
    }

    [JsonIgnore]
    public string WordCountLabel => $"{WordCount} words";
}
