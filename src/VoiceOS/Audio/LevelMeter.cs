namespace VoiceOS.Audio;

/// <summary>
/// Turns raw audio chunks into 0..1 waveform bar heights.
///
/// The first Windows meter normalised every chunk against a running peak that
/// the chunk itself had just set, so the loudest moment was always exactly full
/// scale and the next moment was measured against it. The bars therefore showed
/// the shape of the automatic gain control rather than the shape of the voice:
/// a whisper and a shout drew the same waveform, and a pause read as a cliff.
///
/// This version works in decibels and separates the two jobs that were tangled
/// together. Two slow trackers decide the range the bars span - a noise floor
/// and a peak ceiling - and the instantaneous level is simply mapped into that
/// range. The trackers move over seconds, so they absorb the difference between
/// a quiet onboard microphone and a loud USB condenser; within one sentence the
/// range is effectively fixed, so loud syllables really do draw taller bars
/// than quiet ones.
/// </summary>
public sealed class LevelMeter
{
    /// <summary>Seconds of audio behind one level, matching AudioRecorder's chunking.</summary>
    private const double ChunkSeconds = 0.05;

    // --- Noise floor -------------------------------------------------------

    private const double InitialFloorDb = -58;

    /// <summary>Quietest floor worth tracking; below this is a muted input, not a room.</summary>
    private const double MinFloorDb = -72;

    /// <summary>Loudest floor, so a noisy room cannot swallow speech whole.</summary>
    private const double MaxFloorDb = -42;

    /// <summary>Drop onto a new quiet promptly: about 10% of the gap per chunk.</summary>
    private const double FloorFallTau = 0.5;

    /// <summary>
    /// Creep back up at a fixed slow rate rather than chasing the signal, so a
    /// long unbroken sentence cannot drag the floor up into the middle of the
    /// voice. The next gap between words pulls it straight back down.
    /// </summary>
    private const double FloorRiseDbPerSecond = 0.8;

    // --- Peak ceiling ------------------------------------------------------

    /// <summary>
    /// Starts low because rising is fast and falling is slow: a loud microphone
    /// is caught within a syllable, and starting high would leave a quiet one
    /// flat for seconds.
    /// </summary>
    private const double InitialCeilingDb = -34;

    /// <summary>Nothing quieter than this reads as full scale, whatever the trackers say.</summary>
    private const double MinCeilingDb = -46;

    private const double MaxCeilingDb = -6;

    /// <summary>Rise onto a peak inside two or three chunks.</summary>
    private const double CeilingRiseTau = 0.12;

    /// <summary>
    /// How far above a peak the ceiling settles. Without this the ceiling lands
    /// exactly on each peak and then bleeds down under the next one, so every
    /// local maximum read as full scale and the tops of the waveform came out
    /// flattened off. A couple of decibels of headroom leaves the loudest
    /// syllables room to differ from each other.
    /// </summary>
    private const double CeilingHeadroomDb = 2.5;

    /// <summary>
    /// Bleed down slowly enough that the gap between two syllables cannot lift
    /// the quieter one to full scale, fast enough that a quiet microphone opens
    /// up within a couple of seconds.
    /// </summary>
    private const double CeilingFallDbPerSecond = 5.0;

    /// <summary>
    /// Smallest floor-to-ceiling gap. Guards the division when the trackers
    /// converge - during a steady tone, say - which would otherwise turn a
    /// fraction of a decibel into the full height of the bar.
    /// </summary>
    private const double MinSpanDb = 14;

    /// <summary>
    /// Headroom above the floor before a bar lifts off zero. This is the noise
    /// gate: room tone sits under it, so the waveform rests flat in silence.
    /// </summary>
    private const double GateDb = 7;

    // --- Display envelope --------------------------------------------------

    /// <summary>
    /// A rise is shown at once, a fall decays with this time constant, so the
    /// tail of a syllable eases out instead of dropping to the floor between
    /// one bar and the next. Roughly 60% of the previous height survives a
    /// silent chunk.
    /// </summary>
    private const double ReleaseTau = 0.10;

    /// <summary>Reading for digital silence, low enough to sit under any floor.</summary>
    private const double SilenceDb = -140;

    private double _floorDb = InitialFloorDb;
    private double _ceilingDb = InitialCeilingDb;
    private double _envelope;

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

    /// <summary>Converts an RMS reading to a bar height within the tracked range.</summary>
    public float Normalise(float rms)
    {
        var db = rms > 1e-7f ? 20 * Math.Log10(rms) : SilenceDb;

        Track(db);

        var gateDb = _floorDb + GateDb;
        var level = Math.Clamp((db - gateDb) / (_ceilingDb - gateDb), 0, 1);

        _envelope = Math.Max(level, _envelope * Math.Exp(-ChunkSeconds / ReleaseTau));

        return (float)_envelope;
    }

    /// <summary>Moves the floor and ceiling that define the range of the bars.</summary>
    private void Track(double db)
    {
        if (db < _floorDb)
            _floorDb += (db - _floorDb) * (1 - Math.Exp(-ChunkSeconds / FloorFallTau));
        else
            _floorDb += FloorRiseDbPerSecond * ChunkSeconds;

        _floorDb = Math.Clamp(_floorDb, MinFloorDb, MaxFloorDb);

        if (db > _ceilingDb)
            _ceilingDb += (db + CeilingHeadroomDb - _ceilingDb)
                          * (1 - Math.Exp(-ChunkSeconds / CeilingRiseTau));
        else
            _ceilingDb -= CeilingFallDbPerSecond * ChunkSeconds;

        // The floor moves too, so the span has to be re-imposed every chunk.
        _ceilingDb = Math.Clamp(_ceilingDb,
            Math.Max(_floorDb + MinSpanDb, MinCeilingDb), MaxCeilingDb);
    }

    public void Reset()
    {
        _floorDb = InitialFloorDb;
        _ceilingDb = InitialCeilingDb;
        _envelope = 0;
    }
}
