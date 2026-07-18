using System.Collections.ObjectModel;
using System.IO;
using System.Text.Json;
using System.Windows;

namespace VoiceOS.Data;

/// <summary>
/// Persists dictation history as JSON. Shared singleton so the dictation cycle
/// can append and the dashboard can observe. Port of HistoryStore.swift.
/// </summary>
public sealed class HistoryStore
{
    public static HistoryStore Shared { get; } = new();

    /// <summary>Newest first. Mutated on the UI thread so WPF can bind to it.</summary>
    public ObservableCollection<DictationEntry> Entries { get; } = [];

    public event Action? Changed;

    private readonly string _filePath;
    private static readonly JsonSerializerOptions JsonOptions = new() { WriteIndented = true };

    private HistoryStore() : this(Path.Combine(Settings.AppDataDirectory, "history.json")) { }

    internal HistoryStore(string filePath)
    {
        _filePath = filePath;
        Load();
    }

    public void Add(string text, string appName, double duration)
    {
        var entry = new DictationEntry(text, appName, duration);
        OnUi(() =>
        {
            Entries.Insert(0, entry);
            Save();
            Changed?.Invoke();
        });
    }

    public void Delete(DictationEntry entry)
    {
        OnUi(() =>
        {
            Entries.Remove(entry);
            Save();
            Changed?.Invoke();
        });
    }

    public void Clear()
    {
        OnUi(() =>
        {
            Entries.Clear();
            Save();
            Changed?.Invoke();
        });
    }

    // --- Stats ------------------------------------------------------------

    public int TotalDictations => Entries.Count;

    public int TotalWords => Entries.Sum(e => e.WordCount);

    /// <summary>
    /// Rough time saved: typing the same words at 40 wpm, minus the time
    /// actually spent speaking. Never negative.
    /// </summary>
    public double TimeSavedSeconds
    {
        get
        {
            var typingSeconds = TotalWords / 40.0 * 60.0;
            var spokenSeconds = Entries.Sum(e => e.Duration);
            return Math.Max(0, typingSeconds - spokenSeconds);
        }
    }

    public List<(string App, int Count)> AppUsage =>
        Entries.GroupBy(e => e.AppName)
            .Select(g => (App: g.Key, Count: g.Count()))
            .OrderByDescending(x => x.Count)
            .ToList();

    public static string FormatDuration(double seconds)
    {
        if (seconds < 60) return $"{(int)seconds}s";
        if (seconds < 3600) return $"{(int)(seconds / 60)}m";
        var h = (int)(seconds / 3600);
        var m = (int)(seconds % 3600 / 60);
        return m > 0 ? $"{h}h {m}m" : $"{h}h";
    }

    // --- Persistence ------------------------------------------------------

    private void Load()
    {
        if (!File.Exists(_filePath)) return;

        try
        {
            var decoded = JsonSerializer.Deserialize<List<DictationEntry>>(
                File.ReadAllText(_filePath), JsonOptions);
            if (decoded == null) return;
            foreach (var entry in decoded) Entries.Add(entry);
        }
        catch (Exception ex)
        {
            // Don't lose the user's data silently - keep it aside and start fresh.
            Log.Write($"history.json unreadable ({ex.Message}); backing up and starting fresh.");
            try { File.Copy(_filePath, _filePath + ".bak", overwrite: true); } catch { /* best effort */ }
            Entries.Clear();
        }
    }

    private void Save()
    {
        try
        {
            var tmp = _filePath + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(Entries.ToList(), JsonOptions));
            File.Move(tmp, _filePath, overwrite: true);
        }
        catch (Exception ex)
        {
            Log.Write($"history save failed: {ex.Message}");
        }
    }

    private static void OnUi(Action action)
    {
        var dispatcher = Application.Current?.Dispatcher;
        if (dispatcher == null || dispatcher.CheckAccess()) action();
        else dispatcher.Invoke(action);
    }
}
