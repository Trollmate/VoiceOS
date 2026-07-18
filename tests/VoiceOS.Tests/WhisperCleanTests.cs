using VoiceOS.Whisper;
using Xunit;

namespace VoiceOS.Tests;

public class WhisperCleanTests
{
    [Fact]
    public void Clean_StripsBracketedAnnotations()
    {
        Assert.Equal("Hello world", WhisperTranscriber.Clean("[BLANK_AUDIO] Hello world"));
    }

    [Fact]
    public void Clean_StripsParentheticalAnnotations()
    {
        Assert.Equal("Hello world", WhisperTranscriber.Clean("(wind blowing) Hello world"));
    }

    [Fact]
    public void Clean_CollapsesRunsOfSpacesAndTabs()
    {
        Assert.Equal("a b c", WhisperTranscriber.Clean("a    b\t\tc"));
    }

    [Fact]
    public void Clean_TrimsEachLineAndDropsEmptyOnes()
    {
        Assert.Equal("first\nsecond", WhisperTranscriber.Clean("  first  \n\n   \n  second  \n"));
    }

    [Fact]
    public void Clean_ReturnsEmptyWhenOnlyAnnotationsPresent()
    {
        Assert.Equal(string.Empty, WhisperTranscriber.Clean("[BLANK_AUDIO]\n"));
    }

    [Fact]
    public void Clean_KeepsRealSpeechIntact()
    {
        const string raw = " And so, my fellow Americans, ask not what your country can do for you.\n";
        Assert.Equal(
            "And so, my fellow Americans, ask not what your country can do for you.",
            WhisperTranscriber.Clean(raw));
    }
}
