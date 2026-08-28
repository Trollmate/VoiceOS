using VoiceOS.Audio;
using Xunit;

namespace VoiceOS.Tests;

public class LevelMeterTests
{
    /// <summary>One 50 ms chunk at 16 kHz, as AudioRecorder emits.</summary>
    private const int ChunkSamples = 800;

    private static float[] Tone(float amplitude, int count = ChunkSamples)
    {
        // Alternating +/- amplitude: RMS equals the amplitude exactly.
        var samples = new float[count];
        for (var i = 0; i < count; i++) samples[i] = i % 2 == 0 ? amplitude : -amplitude;
        return samples;
    }

    /// <summary>
    /// Feeds something shaped like speech: bursts at the given amplitude with
    /// room tone between them, for the given number of seconds. Returns the
    /// tallest bar produced, which is what "the waveform fills up" means.
    /// </summary>
    private static float Speak(LevelMeter meter, float amplitude, double seconds,
                               float roomTone = 0.0006f)
    {
        var chunks = (int)(seconds / 0.05);
        var peak = 0f;

        for (var i = 0; i < chunks; i++)
        {
            // Four chunks of voice, two of silence: syllables about 200 ms long.
            var voiced = i % 6 < 4;
            var level = meter.Process(Tone(voiced ? amplitude : roomTone));
            if (voiced) peak = Math.Max(peak, level);
        }

        return peak;
    }

    [Fact]
    public void Rms_OfSilenceIsZero() => Assert.Equal(0, LevelMeter.Rms(new float[100]));

    [Fact]
    public void Rms_OfSquareWaveEqualsAmplitude() =>
        Assert.Equal(0.25f, LevelMeter.Rms(Tone(0.25f)), 4);

    [Fact]
    public void Rms_OfEmptySpanIsZero() =>
        Assert.Equal(0, LevelMeter.Rms(ReadOnlySpan<float>.Empty));

    [Fact]
    public void SilenceReadsZero()
    {
        var meter = new LevelMeter();
        Assert.Equal(0f, meter.Process(new float[ChunkSamples]), 3);
    }

    [Fact]
    public void RoomToneDoesNotLiftTheBars()
    {
        // Two seconds of nothing but a quiet room: the waveform must rest flat
        // rather than dance on amplified noise.
        var meter = new LevelMeter();

        for (var i = 0; i < 40; i++) meter.Process(Tone(0.0006f));

        Assert.Equal(0f, meter.Process(Tone(0.0006f)), 3);
    }

    [Fact]
    public void LoudMicrophoneFillsTheBar()
    {
        var meter = new LevelMeter();
        Assert.True(Speak(meter, 0.2f, 2.0) > 0.95f);
    }

    [Fact]
    public void QuietMicrophoneAlsoFillsTheBar()
    {
        // An onboard mic forty times quieter than a condenser must still reach
        // the top once the meter has had a moment to find its range.
        var meter = new LevelMeter();
        Assert.True(Speak(meter, 0.005f, 3.0) > 0.95f);
    }

    [Fact]
    public void QuietSpeechDrawsShorterBarsThanLoudSpeech()
    {
        // The behaviour this replaced: every chunk was measured against a peak
        // it had just set, so a whisper and a shout drew identical waveforms.
        var meter = new LevelMeter();
        Speak(meter, 0.2f, 2.0);

        var loud = meter.Process(Tone(0.2f));
        var quiet = meter.Process(Tone(0.05f));   // 12 dB down

        Assert.True(loud > 0.95f);
        Assert.True(quiet < loud - 0.2f, $"quiet {quiet} was not clearly below loud {loud}");
    }

    [Fact]
    public void DynamicsSurviveWithinOneUtterance()
    {
        // Three loudnesses in quick succession must come out ordered, without
        // the range tracker flattening them into each other.
        var meter = new LevelMeter();
        Speak(meter, 0.2f, 2.0);

        var loud = meter.Process(Tone(0.2f));
        var middle = meter.Process(Tone(0.07f));
        var soft = meter.Process(Tone(0.02f));

        Assert.True(loud > middle, $"{loud} should exceed {middle}");
        Assert.True(middle > soft, $"{middle} should exceed {soft}");
    }

    [Fact]
    public void TheTailOfASyllableEasesOut()
    {
        // A single silent chunk after speech must not drop the bar to nothing,
        // or every pause would read as the waveform breaking off.
        var meter = new LevelMeter();
        Speak(meter, 0.2f, 2.0);

        var loud = meter.Process(Tone(0.2f));
        var next = meter.Process(new float[ChunkSamples]);

        Assert.InRange(next, 0.4f * loud, 0.9f * loud);
    }

    [Fact]
    public void SustainedSilenceStillSettlesToNothing()
    {
        var meter = new LevelMeter();
        Speak(meter, 0.2f, 2.0);

        // A second of silence is far more than the release needs to run out.
        for (var i = 0; i < 20; i++) meter.Process(new float[ChunkSamples]);

        Assert.Equal(0f, meter.Process(new float[ChunkSamples]), 3);
    }

    [Fact]
    public void LevelsAlwaysStayWithinUnitRange()
    {
        var meter = new LevelMeter();
        foreach (var amplitude in new[] { 0f, 0.001f, 0.05f, 0.5f, 1f, 5f })
        {
            Assert.InRange(meter.Process(Tone(amplitude)), 0f, 1f);
        }
    }

    [Fact]
    public void ResetReturnsToTheStartingRange()
    {
        var meter = new LevelMeter();
        Speak(meter, 0.5f, 2.0);
        meter.Reset();

        // Back to defaults: the loud microphone's range is forgotten, so a quiet
        // one is free to open the bars up again.
        Assert.True(Speak(meter, 0.005f, 3.0) > 0.95f);
    }
}
