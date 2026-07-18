using System.IO;

namespace VoiceOS.Audio;

/// <summary>Writes 16 kHz mono 16-bit PCM WAV. Port of the macOS WAVWriter.</summary>
public static class WavWriter
{
    public static void Write(IReadOnlyList<float> samples, string path)
    {
        File.WriteAllBytes(path, Build(samples));
    }

    /// <summary>Builds the complete WAV file in memory. Split out for testing.</summary>
    public static byte[] Build(IReadOnlyList<float> samples)
    {
        const uint sampleRate = 16000;
        const ushort bitsPerSample = 16;
        const ushort channels = 1;
        const uint byteRate = sampleRate * channels * bitsPerSample / 8;
        const ushort blockAlign = channels * (bitsPerSample / 8);
        var dataSize = (uint)(samples.Count * 2);

        using var stream = new MemoryStream(44 + samples.Count * 2);
        using var w = new BinaryWriter(stream);

        w.Write("RIFF"u8.ToArray());
        w.Write(36 + dataSize);
        w.Write("WAVE"u8.ToArray());
        w.Write("fmt "u8.ToArray());
        w.Write(16u);                 // fmt chunk size
        w.Write((ushort)1);           // PCM
        w.Write(channels);
        w.Write(sampleRate);
        w.Write(byteRate);
        w.Write(blockAlign);
        w.Write(bitsPerSample);
        w.Write("data"u8.ToArray());
        w.Write(dataSize);

        foreach (var sample in samples)
        {
            var clamped = Math.Clamp(sample, -1f, 1f);
            w.Write((short)(clamped * 32767));
        }

        w.Flush();
        return stream.ToArray();
    }
}
