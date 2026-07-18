using System.Text.RegularExpressions;

namespace VoiceOS.Whisper;

public sealed class WhisperMissingException(string message) : Exception(message);

public sealed class WhisperFailedException(string message) : Exception(message);

/// <summary>
/// Transcribes a WAV file. Delegates to <see cref="WhisperServer"/>, which keeps
/// the model resident so repeated dictations don't pay the model load cost.
/// Port of WhisperTranscriber.swift.
/// </summary>
public sealed class WhisperTranscriber
{
    public string Transcribe(string wavPath) =>
        WhisperServer.Shared.TranscribeAsync(wavPath).GetAwaiter().GetResult();

    public Task<string> TranscribeAsync(string wavPath, CancellationToken cancellation = default) =>
        WhisperServer.Shared.TranscribeAsync(wavPath, cancellation);

    /// <summary>
    /// Strips whisper artifacts: bracketed or parenthesised non-speech
    /// annotations such as [BLANK_AUDIO] or (wind blowing), collapsed
    /// whitespace, empty lines.
    /// </summary>
    public static string Clean(string raw)
    {
        var text = Regex.Replace(raw, @"\[[^\]]*\]|\([^)]*\)", string.Empty);
        text = Regex.Replace(text, @"[ \t]+", " ");

        var lines = text.Split('\n')
            .Select(line => line.Trim())
            .Where(line => line.Length > 0);

        return string.Join("\n", lines);
    }
}
