using NAudio.Wave;
using VoiceOS.Audio;
using Xunit;

namespace VoiceOS.Tests;

public class AudioPipelineTests
{
    /// <summary>Emits a fixed number of frames of a constant per-channel value.</summary>
    private sealed class ConstantProvider(WaveFormat format, int frames, params float[] channelValues)
        : ISampleProvider
    {
        private int _framesLeft = frames;

        public WaveFormat WaveFormat { get; } = format;

        public int Read(float[] buffer, int offset, int count)
        {
            var channels = WaveFormat.Channels;
            var framesToWrite = Math.Min(_framesLeft, count / channels);

            for (var frame = 0; frame < framesToWrite; frame++)
            for (var ch = 0; ch < channels; ch++)
                buffer[offset + frame * channels + ch] = channelValues[ch];

            _framesLeft -= framesToWrite;
            return framesToWrite * channels;
        }
    }

    [Fact]
    public void MonoMix_AveragesStereoChannels()
    {
        var format = WaveFormat.CreateIeeeFloatWaveFormat(16000, 2);
        var mono = new MonoMixSampleProvider(new ConstantProvider(format, 10, 1.0f, 0.0f));

        var buffer = new float[10];
        var read = mono.Read(buffer, 0, buffer.Length);

        Assert.Equal(10, read);
        Assert.All(buffer, v => Assert.Equal(0.5f, v, 5));
    }

    [Fact]
    public void MonoMix_AveragesFourChannels()
    {
        var format = WaveFormat.CreateIeeeFloatWaveFormat(16000, 4);
        var mono = new MonoMixSampleProvider(new ConstantProvider(format, 8, 1.0f, 1.0f, 0.0f, 0.0f));

        var buffer = new float[8];
        var read = mono.Read(buffer, 0, buffer.Length);

        Assert.Equal(8, read);
        Assert.All(buffer, v => Assert.Equal(0.5f, v, 5));
    }

    [Fact]
    public void MonoMix_ReportsMonoOutputFormat()
    {
        var format = WaveFormat.CreateIeeeFloatWaveFormat(48000, 2);
        var mono = new MonoMixSampleProvider(new ConstantProvider(format, 1, 0f, 0f));

        Assert.Equal(1, mono.WaveFormat.Channels);
        Assert.Equal(48000, mono.WaveFormat.SampleRate);
    }

    [Theory]
    [InlineData(48000)]
    [InlineData(44100)]
    [InlineData(16000)]
    public void ConvertAll_ResamplesToSixteenKilohertz(int inputRate)
    {
        // One second of stereo audio at the input rate.
        var format = WaveFormat.CreateIeeeFloatWaveFormat(inputRate, 2);
        var source = new ConstantProvider(format, inputRate, 0.5f, 0.5f);

        var samples = ResamplePipeline.ConvertAll(source);

        // Resamplers carry a little latency, so allow a small tolerance around
        // the one-second-at-16 kHz target.
        Assert.InRange(samples.Length, 15500, 16500);
    }

    [Fact]
    public void ConvertAll_PreservesSignalAmplitude()
    {
        var format = WaveFormat.CreateIeeeFloatWaveFormat(48000, 1);
        var source = new ConstantProvider(format, 48000, 0.5f);

        var samples = ResamplePipeline.ConvertAll(source);

        // Skip the resampler's ramp-in region before checking the steady state.
        var steady = samples.Skip(1000).Take(1000).ToArray();
        Assert.All(steady, v => Assert.Equal(0.5f, v, 2));
    }
}
