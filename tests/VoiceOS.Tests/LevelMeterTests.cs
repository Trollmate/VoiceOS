using VoiceOS.Audio;
using Xunit;

namespace VoiceOS.Tests;

public class LevelMeterTests
{
    private static float[] Tone(float amplitude, int count = 400)
    {
        // Alternating +/- amplitude: RMS equals the amplitude exactly.
        var samples = new float[count];
        for (var i = 0; i < count; i++) samples[i] = i % 2 == 0 ? amplitude : -amplitude;
        return samples;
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
    public void FirstLoudChunkReachesFullScale()
    {
        var meter = new LevelMeter();
        Assert.Equal(1.0f, meter.Process(Tone(0.3f)), 3);
    }

    [Fact]
    public void QuietMicrophoneStillReachesFullScale()
    {
        // The bug this replaced: a quiet onboard mic (RMS ~0.005) produced
        // roughly 0.15 with the old fixed gain, leaving the waveform near flat.
        var meter = new LevelMeter();
        Assert.Equal(1.0f, meter.Process(Tone(0.005f)), 3);
    }

    [Fact]
    public void SilenceStaysNearTheBottom()
    {
        var meter = new LevelMeter();
        meter.Process(Tone(0.3f));                    // establish a loud peak
        var level = meter.Process(new float[400]);    // then pure silence

        Assert.Equal(0f, level, 3);
    }

    [Fact]
    public void QuietRoomToneDoesNotFillTheBar()
    {
        // Room tone well below the reference floor must stay visibly low, or
        // the waveform would dance during silence.
        var meter = new LevelMeter();
        Assert.True(meter.Process(Tone(0.0005f)) < 0.2f);
    }

    [Fact]
    public void HalfPeakSignalSitsBetweenTheExtremes()
    {
        var meter = new LevelMeter();
        meter.Process(Tone(0.4f));
        var level = meter.Process(Tone(0.2f));

        Assert.InRange(level, 0.4f, 0.85f);
    }

    [Fact]
    public void PeakDecaysSoLaterQuietSpeechRecovers()
    {
        var meter = new LevelMeter();
        meter.Process(Tone(0.4f));

        // Four seconds of silence at 20 chunks/second.
        for (var i = 0; i < 80; i++) meter.Process(new float[400]);

        // Quiet speech afterwards should read high again, not stay crushed.
        Assert.True(meter.Process(Tone(0.05f)) > 0.7f);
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
    public void ResetClearsThePeak()
    {
        var meter = new LevelMeter();
        meter.Process(Tone(0.5f));
        meter.Reset();

        // With the peak cleared, a quiet chunk is full scale again.
        Assert.Equal(1.0f, meter.Process(Tone(0.01f)), 3);
    }
}
