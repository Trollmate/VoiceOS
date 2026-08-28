namespace VoiceOS.Overlay;

/// <summary>
/// Paces incoming mic levels onto the render clock for <see cref="WaveformControl"/>.
///
/// Levels do not arrive on a clean 20 Hz beat. WASAPI hands the recorder one
/// buffer of about 100 ms at a time, which the recorder splits into two levels
/// and raises back to back - so two arrive together and then nothing comes for
/// a tenth of a second. Shifting a bar in the moment a level arrives makes the
/// waveform jump two bar widths sideways, stand still, and jump again.
///
/// So arrivals are queued here and the bars advance by real elapsed time,
/// consuming one level for each bar width travelled. The scroll runs a few
/// percent fast or slow to hold a small backlog, which absorbs both the burst
/// arrival and the drift between the audio clock and the display clock without
/// ever being visible. If the queue does run dry the scroll never stops: it
/// carries the last level on, decaying, so a stall in capture reads as the
/// waveform easing off and the end of a recording runs out to flat instead of
/// freezing mid-stroke.
///
/// Deliberately free of WPF so the timing can be stepped frame by frame.
/// </summary>
public sealed class WaveformScroll
{
    /// <summary>
    /// Seconds a bar takes to travel its own width plus gap, matching the 50 ms
    /// level chunks AudioRecorder emits. 26 bars therefore hold about 1.3 s of
    /// audio, and the waveform crosses the pill in that time.
    /// </summary>
    public const double BarSeconds = 0.05;

    /// <summary>
    /// Levels the pacer tries to keep in hand. Two is about 100 ms of slack -
    /// enough that the queue still has something in it at the end of the gap
    /// between one burst of arrivals and the next, and short enough that the
    /// waveform is not visibly behind the voice.
    /// </summary>
    private const double TargetQueueDepth = 2.0;

    /// <summary>
    /// The queue depth swings by a whole burst as levels arrive, so the pacer
    /// steers by a smoothed depth. Otherwise it would chase the burst pattern
    /// and turn it back into visible speed changes.
    /// </summary>
    private const double DepthTau = 0.25;

    /// <summary>How hard the queue depth pulls on the scroll speed, and its limit.</summary>
    private const double PaceGain = 0.18;
    private const double MaxPaceShift = 0.3;

    /// <summary>
    /// What is left of the previous bar when the queue has run dry and one has
    /// to be invented. Five or six bars later the waveform has run out to flat.
    /// </summary>
    private const double StarvedDecay = 0.55;

    /// <summary>Below this an invented bar is simply flat, which lets the scroll stop.</summary>
    private const float FlatLevel = 0.01f;

    /// <summary>
    /// Longest step honoured in one go. A stall - hidden window, busy machine -
    /// should resume the scroll, not teleport the whole waveform.
    /// </summary>
    private const double MaxStep = 0.25;

    /// <summary>
    /// Bar heights, oldest first. One more than is drawn: index 0 is on its way
    /// out past the left edge while the last slides in from the right.
    /// </summary>
    private readonly float[] _bars;

    private readonly Queue<float> _pending = new();

    private double _phase;
    private double _depth;
    private long _shifted;

    public WaveformScroll(int barCount)
    {
        BarCount = barCount;
        _bars = new float[barCount + 1];
    }

    /// <summary>How many bars are on screen; <see cref="Bars"/> holds one more.</summary>
    public int BarCount { get; }

    /// <summary>Bar heights, oldest first, one longer than <see cref="BarCount"/>.</summary>
    public ReadOnlySpan<float> Bars => _bars;

    /// <summary>Fraction of a bar width travelled since the last shift, 0..1.</summary>
    public double Phase => _phase;

    /// <summary>Levels queued but not yet scrolled in.</summary>
    public int Pending => _pending.Count;

    /// <summary>
    /// Bar widths scrolled since the last <see cref="Clear"/>, part-bar included.
    /// The motion is continuous, so this only ever climbs, and how evenly it
    /// climbs is exactly how smooth the waveform looks.
    /// </summary>
    public double Travelled => _shifted + _phase;

    /// <summary>Run out to flat with nothing waiting: the scroll can stop.</summary>
    public bool IsIdle
    {
        get
        {
            if (_pending.Count > 0) return false;

            foreach (var bar in _bars)
            {
                if (bar > 0f) return false;
            }

            return true;
        }
    }

    /// <summary>Queues one level, already normalised to 0..1, to be scrolled in.</summary>
    public void Push(float level)
    {
        // A backlog this deep means the scroll has been stalled and the oldest
        // levels would arrive already off the far end of the waveform.
        if (_pending.Count >= BarCount) _pending.Dequeue();

        _pending.Enqueue(Math.Clamp(level, 0f, 1f));
    }

    /// <summary>Moves the waveform on by one frame's worth of real time.</summary>
    public void Advance(double seconds)
    {
        if (seconds <= 0) return;
        seconds = Math.Min(seconds, MaxStep);

        _depth += (_pending.Count - _depth) * (1 - Math.Exp(-seconds / DepthTau));
        _phase += seconds / BarSeconds * Pace();

        while (_phase >= 1.0)
        {
            _phase -= 1.0;
            ShiftIn(_pending.Count > 0 ? _pending.Dequeue() : Starved());
        }
    }

    public void Clear()
    {
        _pending.Clear();
        Array.Clear(_bars);
        _phase = 0;
        _depth = 0;
        _shifted = 0;
    }

    /// <summary>
    /// Scroll speed as a multiple of one bar per <see cref="BarSeconds"/>, held
    /// within a few percent of nominal where the correction cannot be seen.
    /// </summary>
    private double Pace()
    {
        var drift = (_depth - TargetQueueDepth) * PaceGain;
        return Math.Clamp(1.0 + drift, 1.0 - MaxPaceShift, 1.0 + MaxPaceShift);
    }

    /// <summary>Stands in for a level that never came, carrying the last one on.</summary>
    private float Starved()
    {
        var carried = (float)(_bars[^1] * StarvedDecay);
        return carried < FlatLevel ? 0f : carried;
    }

    private void ShiftIn(float level)
    {
        Array.Copy(_bars, 1, _bars, 0, _bars.Length - 1);
        _bars[^1] = level;
        _shifted++;
    }
}
