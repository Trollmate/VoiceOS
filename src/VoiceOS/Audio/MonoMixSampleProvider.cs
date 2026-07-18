using NAudio.Wave;

namespace VoiceOS.Audio;

/// <summary>
/// Mixes any channel count down to mono by averaging. NAudio ships
/// StereoToMonoSampleProvider, but that only handles exactly two channels and
/// microphone mix formats are sometimes 4 or 6.
/// </summary>
public sealed class MonoMixSampleProvider : ISampleProvider
{
    private readonly ISampleProvider _source;
    private readonly int _channels;
    private float[] _buffer = [];

    public MonoMixSampleProvider(ISampleProvider source)
    {
        _source = source;
        _channels = source.WaveFormat.Channels;
        WaveFormat = WaveFormat.CreateIeeeFloatWaveFormat(source.WaveFormat.SampleRate, 1);
    }

    public WaveFormat WaveFormat { get; }

    public int Read(float[] buffer, int offset, int count)
    {
        if (_channels == 1) return _source.Read(buffer, offset, count);

        var needed = count * _channels;
        if (_buffer.Length < needed) _buffer = new float[needed];

        var read = _source.Read(_buffer, 0, needed);
        var frames = read / _channels;

        for (var frame = 0; frame < frames; frame++)
        {
            float sum = 0;
            for (var ch = 0; ch < _channels; ch++) sum += _buffer[frame * _channels + ch];
            buffer[offset + frame] = sum / _channels;
        }

        return frames;
    }
}
