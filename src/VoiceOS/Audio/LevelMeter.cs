namespace VoiceOS.Audio;

/// <summary>
/// Turns raw audio chunks into 0..1 waveform bar heights.
///
/// The macOS build used a fixed curve, min(1, pow(rms * 14, 0.7)), tuned for
/// Mac microphone gain. Windows capture devices vary far more - an onboard
/// Realtek mic can sit ten times quieter than a USB condenser - so a fixed gain
/// leaves the waveform flat on some machines and clipped on others.
///
/// Instead the meter normalises against a decaying running peak, so the bars
/// scale to whatever the current microphone actually delivers. The peak is
/// floored so that silence stays near the bottom rather than being amplified
/// into noise.
/// </summary>
public sealed class LevelMeter
{
    /// <summary>
    /// Below this RMS the input is treated as room tone and the bar reads zero.
    /// Without an explicit gate, normalising against a decayed peak would
    /// amplify near-silence and leave the waveform twitching when nobody speaks.
    /// </summary>
    private const double NoiseGate = 0.002;

    /// <summary>
    /// Floor for the reference level, so a barely-audible signal just above the
    /// gate cannot map to full scale. Deliberately close to the gate: a quiet
    /// onboard microphone speaking at ~0.005 RMS should still fill the bar.
    /// </summary>
    private const double MinimumReference = 0.003;

    /// <summary>Loudest reference, so a single clip doesn't flatten everything after it.</summary>
    private const double MaximumReference = 0.5;

    /// <summary>Per-chunk decay. At ~40 chunks/second the peak halves in about 0.6 s.</summary>
    private const double PeakDecay = 0.97;

    /// <summary>Curve shape. Below 1 lifts quiet speech into visible range.</summary>
    private const double Exponent = 0.65;

    private double _peak;

    /// <summary>Root mean square of a block of mono samples.</summary>
    public static float Rms(ReadOnlySpan<float> samples)
    {
        if (samples.Length == 0) return 0;

        double sum = 0;
        foreach (var sample in samples) sum += (double)sample * sample;
        return (float)Math.Sqrt(sum / samples.Length);
    }

    /// <summary>Feeds one chunk and returns its bar height, 0..1.</summary>
    public float Process(ReadOnlySpan<float> samples) => Normalise(Rms(samples));

    /// <summary>Converts an RMS reading to a bar height against the running peak.</summary>
    public float Normalise(float rms)
    {
        // Decay first, and unconditionally: the peak must keep falling through
        // silence, or quiet speech after a loud passage would stay crushed.
        _peak = Math.Max(rms, _peak * PeakDecay);

        if (rms < NoiseGate) return 0;

        var reference = Math.Clamp(_peak, MinimumReference, MaximumReference);
        var ratio = rms / reference;

        return (float)Math.Clamp(Math.Pow(ratio, Exponent), 0, 1);
    }

    public void Reset() => _peak = 0;
}
