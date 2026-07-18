using NAudio.Wave;
using NAudio.Wave.SampleProviders;

namespace VoiceOS.Audio;

/// <summary>
/// Converts arbitrary capture buffers to whisper's input format: 16 kHz mono
/// float32. Push bytes in, pull converted samples out.
///
/// Split out from AudioRecorder so the conversion maths can be tested without
/// a microphone.
/// </summary>
public sealed class ResamplePipeline
{
    public const int TargetSampleRate = 16000;

    private readonly BufferedWaveProvider _buffered;
    private readonly ISampleProvider _output;
    private float[] _scratch = new float[8192];

    public ResamplePipeline(WaveFormat inputFormat)
    {
        _buffered = new BufferedWaveProvider(inputFormat)
        {
            ReadFully = false,
            DiscardOnBufferOverflow = true,
            BufferDuration = TimeSpan.FromSeconds(5)
        };

        ISampleProvider provider = _buffered.ToSampleProvider();
        provider = new MonoMixSampleProvider(provider);

        if (provider.WaveFormat.SampleRate != TargetSampleRate)
        {
            provider = new WdlResamplingSampleProvider(provider, TargetSampleRate);
        }

        _output = provider;
    }

    /// <summary>Feeds raw capture bytes in the input format.</summary>
    public void Write(byte[] buffer, int offset, int count) =>
        _buffered.AddSamples(buffer, offset, count);

    /// <summary>
    /// Drains everything currently convertible and appends it to
    /// <paramref name="destination"/>.
    /// </summary>
    public void DrainInto(List<float> destination)
    {
        while (true)
        {
            var read = _output.Read(_scratch, 0, _scratch.Length);
            if (read <= 0) break;
            destination.AddRange(_scratch.AsSpan(0, read).ToArray());
            if (read < _scratch.Length) break;
        }
    }

    /// <summary>Converts a whole sample provider to 16 kHz mono float samples.</summary>
    public static float[] ConvertAll(ISampleProvider source)
    {
        ISampleProvider provider = new MonoMixSampleProvider(source);
        if (provider.WaveFormat.SampleRate != TargetSampleRate)
        {
            provider = new WdlResamplingSampleProvider(provider, TargetSampleRate);
        }

        var result = new List<float>();
        var buffer = new float[16384];
        int read;
        while ((read = provider.Read(buffer, 0, buffer.Length)) > 0)
        {
            result.AddRange(buffer.AsSpan(0, read).ToArray());
        }
        return result.ToArray();
    }
}
