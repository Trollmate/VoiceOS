using System.Globalization;
using System.IO;
using System.Text.Json;
using VoiceOS.Data;
using VoiceOS.Voice;
using Xunit;

namespace VoiceOS.Tests;

public class VoiceProtocolTests
{
    private static Settings Prefs(bool enabled = true, bool replies = true, string name = "af_heart", double speed = 1.1) =>
        new() { VoiceEnabled = enabled, SpeakReplies = replies, VoiceName = name, VoiceSpeed = speed };

    [Theory]
    [InlineData(true, true, false)]
    [InlineData(true, false, true)]
    [InlineData(false, true, true)]
    [InlineData(false, false, true)]
    public void RepliesAreHeardOnlyWithVoiceOnAndRepliesWanted(bool enabled, bool replies, bool muted)
    {
        Assert.Equal(muted, VoiceProtocol.IsMuted(Prefs(enabled, replies)));
    }

    [Fact]
    public void ServeArgumentsCarryTheSettings()
    {
        var arguments = VoiceProtocol.ServeArguments(@"C:\Data\Kokoro-82M", Prefs(name: "bf_emma", speed: 1.3));

        Assert.Equal(
            new[] { "serve", "--model-dir", @"C:\Data\Kokoro-82M", "--voice", "bf_emma", "--speed", "1.3", "--exit-with-stdin" },
            arguments);
    }

    [Fact]
    public void ServeArgumentsMuteWhenRepliesAreOff()
    {
        var arguments = VoiceProtocol.ServeArguments("dir", Prefs(replies: false));

        Assert.Contains("--muted", arguments);
        Assert.Equal("--exit-with-stdin", arguments[^1]);
    }

    [Fact]
    public void SpeedIsWrittenWithAPointOnAGermanWindows()
    {
        var before = CultureInfo.CurrentCulture;
        try
        {
            CultureInfo.CurrentCulture = new CultureInfo("de-DE");
            Assert.Equal("1.1", VoiceProtocol.FormatSpeed(1.1));
            Assert.Contains("\"speed\":1.1", VoiceProtocol.Config(Prefs()));
        }
        finally
        {
            CultureInfo.CurrentCulture = before;
        }
    }

    [Fact]
    public void UnknownVoiceAndWildSpeedFallBack()
    {
        var arguments = VoiceProtocol.ServeArguments("dir", Prefs(name: "xx_nobody", speed: 9));

        Assert.Equal(VoiceProtocol.DefaultVoice, arguments[4]);
        Assert.Equal("1.8", arguments[6]);
        Assert.Equal(0.7, VoiceProtocol.ClampSpeed(0.1));
        Assert.Equal(VoiceProtocol.DefaultSpeed, VoiceProtocol.ClampSpeed(double.NaN));
        Assert.Equal(1.2, VoiceProtocol.ClampSpeed(1.2000000000000002));
    }

    [Fact]
    public void SpeakIsOneLineEvenForAMultiLineReply()
    {
        var line = VoiceProtocol.Speak("First line.\nSecond \"quoted\" line, für dich.", VoiceSource.Assistant);

        Assert.DoesNotContain("\n", line);
        using var document = JsonDocument.Parse(line);
        Assert.Equal("speak", document.RootElement.GetProperty("cmd").GetString());
        Assert.Equal("First line.\nSecond \"quoted\" line, für dich.", document.RootElement.GetProperty("text").GetString());
        Assert.Equal("assistant", document.RootElement.GetProperty("source").GetString());
    }

    [Fact]
    public void UserSourceIsSpelledTheWayTheProgramExpects()
    {
        using var document = JsonDocument.Parse(VoiceProtocol.Speak("Hi.", VoiceSource.User));
        Assert.Equal("user", document.RootElement.GetProperty("source").GetString());
    }

    [Fact]
    public void ConfigCarriesVoiceSpeedAndMuting()
    {
        using var document = JsonDocument.Parse(VoiceProtocol.Config(Prefs(replies: false, name: "am_adam", speed: 0.9)));
        var root = document.RootElement;

        Assert.Equal("config", root.GetProperty("cmd").GetString());
        Assert.Equal("am_adam", root.GetProperty("voice").GetString());
        Assert.Equal(0.9, root.GetProperty("speed").GetDouble());
        Assert.True(root.GetProperty("muted").GetBoolean());
    }

    [Fact]
    public void FixedMessages()
    {
        Assert.Equal("""{"cmd":"stop"}""", VoiceProtocol.Stop());
        Assert.Equal("""{"cmd":"status"}""", VoiceProtocol.Status());
    }

    [Fact]
    public void ParsesReplies()
    {
        Assert.Equal(new VoiceStatus("speaking", null, false),
            VoiceProtocol.ParseReply("""{"ok":true,"state":"speaking","muted":false}"""));
        Assert.Equal(new VoiceStatus("unavailable", "Voice not downloaded", true),
            VoiceProtocol.ParseReply("""{"ok":true,"state":"unavailable","detail":"Voice not downloaded","muted":true}"""));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("HTTP/1.1 400 Bad Request")]
    [InlineData("[1,2]")]
    [InlineData("""{"ok":true}""")]
    public void IgnoresAnythingThatIsNotAReply(string? line)
    {
        Assert.Null(VoiceProtocol.ParseReply(line));
    }

    [Fact]
    public void ParsesDownloadProgress()
    {
        var step = VoiceProtocol.ParseDownloadLine("progress 165000000 330000000");

        Assert.NotNull(step);
        Assert.Equal(DownloadLineKind.Progress, step.Kind);
        Assert.Equal(165_000_000, step.Done);
        Assert.Equal(330_000_000, step.Total);
        Assert.Equal(0.5, step.Fraction, 3);
    }

    [Fact]
    public void ParsesDownloadEnd()
    {
        Assert.Equal(DownloadLineKind.Done, VoiceProtocol.ParseDownloadLine("done")?.Kind);

        var failure = VoiceProtocol.ParseDownloadLine("error kokoro-v1_0.pth failed its checksum");
        Assert.Equal(DownloadLineKind.Error, failure?.Kind);
        Assert.Equal("kokoro-v1_0.pth failed its checksum", failure?.Message);

        Assert.False(string.IsNullOrEmpty(VoiceProtocol.ParseDownloadLine("error")?.Message));
    }

    [Theory]
    [InlineData("progress")]
    [InlineData("progress 1")]
    [InlineData("progress a b")]
    [InlineData("progress -1 5")]
    [InlineData("errors everywhere")]
    [InlineData("listening on 127.0.0.1:47811")]
    public void IgnoresOtherOutput(string line)
    {
        Assert.Null(VoiceProtocol.ParseDownloadLine(line));
    }

    [Fact]
    public void ProgressNeverLeavesZeroToOne()
    {
        Assert.Equal(0.0, new DownloadLine(DownloadLineKind.Progress, 5, 0).Fraction);
        Assert.Equal(1.0, new DownloadLine(DownloadLineKind.Progress, 9, 5).Fraction);
    }

    [Fact]
    public void VoiceSettingsSurviveASaveAndLoad()
    {
        var path = Path.Combine(Path.GetTempPath(), $"voiceos-settings-{Guid.NewGuid():N}.json");
        try
        {
            Prefs(enabled: true, replies: false, name: "bm_george", speed: 1.4).Save(path);
            var loaded = Settings.Load(path);

            Assert.True(loaded.VoiceEnabled);
            Assert.False(loaded.SpeakReplies);
            Assert.Equal("bm_george", loaded.VoiceName);
            Assert.Equal(1.4, loaded.VoiceSpeed);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void OlderSettingsFilesGetVoiceDefaults()
    {
        var path = Path.Combine(Path.GetTempPath(), $"voiceos-settings-{Guid.NewGuid():N}.json");
        try
        {
            File.WriteAllText(path, """{"Hotkey":"RightAlt","Language":"auto","Model":"ggml-base.bin"}""");
            var loaded = Settings.Load(path);

            Assert.False(loaded.VoiceEnabled);
            Assert.True(loaded.SpeakReplies);
            Assert.Equal(VoiceProtocol.DefaultVoice, loaded.VoiceName);
            Assert.Equal(VoiceProtocol.DefaultSpeed, loaded.VoiceSpeed);
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void EveryVoiceIsAKokoroId()
    {
        Assert.Contains(VoiceProtocol.Voices, v => v.Id == VoiceProtocol.DefaultVoice);
        Assert.All(VoiceProtocol.Voices, v => Assert.Matches("^[ab][fm]_[a-z]+$", v.Id));
    }
}
