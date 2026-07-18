using System.IO;
using NAudio.Wave;

namespace VoiceOS.Audio;

/// <summary>
/// Decodes any format Media Foundation supports (mp3, m4a, wav, aac, wma, mp4,
/// mov) to 16 kHz mono float32 - whisper's input format. Windows counterpart of
/// AudioFileDecoder.swift, which used AVAssetReader. No ffmpeg needed either way.
/// </summary>
public static class AudioFileDecoder
{
    public static float[] DecodeToSamples(string path)
    {
        if (!File.Exists(path)) throw new FileNotFoundException("File not found.", path);

        try
        {
            // WaveFileReader handles plain WAV without involving Media Foundation,
            // which avoids a codec round-trip for the common case.
            if (Path.GetExtension(path).Equals(".wav", StringComparison.OrdinalIgnoreCase))
            {
                using var wav = new WaveFileReader(path);
                return ResamplePipeline.ConvertAll(wav.ToSampleProvider());
            }

            using var reader = new MediaFoundationReader(path);
            return ResamplePipeline.ConvertAll(reader.ToSampleProvider());
        }
        catch (Exception ex)
        {
            throw new InvalidOperationException($"Could not read audio: {ex.Message}", ex);
        }
    }
}
