using System.IO;
using VoiceOS.Data;
using Xunit;

namespace VoiceOS.Tests;

public class HistoryStoreTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "voiceos-tests-" + Guid.NewGuid().ToString("N"));

    private string HistoryPath => Path.Combine(_dir, "history.json");

    public HistoryStoreTests() => Directory.CreateDirectory(_dir);

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch { /* temp dir */ }
    }

    private HistoryStore NewStore() =>
        (HistoryStore)Activator.CreateInstance(
            typeof(HistoryStore),
            System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance,
            binder: null,
            args: [HistoryPath],
            culture: null)!;

    [Fact]
    public void Add_InsertsNewestFirst()
    {
        var store = NewStore();
        store.Add("first", "Notepad", 1.0);
        store.Add("second", "Notepad", 1.0);

        Assert.Equal(2, store.Entries.Count);
        Assert.Equal("second", store.Entries[0].Text);
    }

    [Fact]
    public void Add_PersistsAcrossInstances()
    {
        NewStore().Add("remembered", "Chrome", 2.0);

        var reloaded = NewStore();
        Assert.Single(reloaded.Entries);
        Assert.Equal("remembered", reloaded.Entries[0].Text);
        Assert.Equal("Chrome", reloaded.Entries[0].AppName);
    }

    [Fact]
    public void Delete_RemovesOnlyTheGivenEntry()
    {
        var store = NewStore();
        store.Add("keep", "App", 1.0);
        store.Add("drop", "App", 1.0);

        store.Delete(store.Entries.First(e => e.Text == "drop"));

        Assert.Single(store.Entries);
        Assert.Equal("keep", store.Entries[0].Text);
    }

    [Fact]
    public void Clear_EmptiesTheStore()
    {
        var store = NewStore();
        store.Add("a", "App", 1.0);
        store.Clear();

        Assert.Empty(store.Entries);
        Assert.Empty(NewStore().Entries);
    }

    [Fact]
    public void TotalWords_SumsWordCounts()
    {
        var store = NewStore();
        store.Add("one two three", "App", 1.0);
        store.Add("four five", "App", 1.0);

        Assert.Equal(5, store.TotalWords);
        Assert.Equal(2, store.TotalDictations);
    }

    [Fact]
    public void TimeSaved_IsTypingTimeMinusSpeakingTime()
    {
        var store = NewStore();
        // 40 words at 40 wpm is 60 s of typing; spoken in 10 s saves 50 s.
        store.Add(string.Join(' ', Enumerable.Repeat("word", 40)), "App", 10.0);

        Assert.Equal(50.0, store.TimeSavedSeconds, 1);
    }

    [Fact]
    public void TimeSaved_NeverGoesNegative()
    {
        var store = NewStore();
        store.Add("one", "App", 600.0);

        Assert.Equal(0, store.TimeSavedSeconds);
    }

    [Fact]
    public void AppUsage_RanksByCountDescending()
    {
        var store = NewStore();
        store.Add("a", "Chrome", 1);
        store.Add("b", "Notepad", 1);
        store.Add("c", "Chrome", 1);

        var usage = store.AppUsage;

        Assert.Equal("Chrome", usage[0].App);
        Assert.Equal(2, usage[0].Count);
        Assert.Equal("Notepad", usage[1].App);
    }

    [Fact]
    public void Load_BacksUpCorruptFileAndStartsFresh()
    {
        File.WriteAllText(HistoryPath, "{ this is not valid json");

        var store = NewStore();

        Assert.Empty(store.Entries);
        Assert.True(File.Exists(HistoryPath + ".bak"));
    }

    [Theory]
    [InlineData(45, "45s")]
    [InlineData(90, "1m")]
    [InlineData(3600, "1h")]
    [InlineData(5400, "1h 30m")]
    public void FormatDuration_MatchesMacOsFormatting(double seconds, string expected)
    {
        Assert.Equal(expected, HistoryStore.FormatDuration(seconds));
    }
}
