using VoiceOS.Overlay;
using Xunit;

namespace VoiceOS.Tests;

public class WaveformScrollTests
{
    private const int Bars = 26;
    private const double Frame = 1.0 / 60;

    /// <summary>Bar widths a frame covers when the scroll runs at nominal speed.</summary>
    private const double NominalStep = Frame / WaveformScroll.BarSeconds;

    /// <summary>
    /// Runs the scroll against the cadence AudioRecorder really produces - two
    /// levels raised back to back every 100 ms - and reports how evenly it moved
    /// once the queue had primed.
    /// </summary>
    private static (double Slowest, double Fastest, double Travelled, int Pushed) Run(
        WaveformScroll scroll, double seconds, float level = 0.5f, double settle = 0.4)
    {
        var slowest = double.MaxValue;
        var fastest = 0.0;
        var previous = scroll.Travelled;
        var pushed = 0;
        var now = 0.0;
        var nextBurst = 0.0;

        var frames = (int)(seconds / Frame);

        for (var i = 0; i < frames; i++)
        {
            now += Frame;

            while (nextBurst <= now)
            {
                scroll.Push(level);
                scroll.Push(level);
                pushed += 2;
                nextBurst += 0.1;
            }

            scroll.Advance(Frame);

            var step = scroll.Travelled - previous;
            previous = scroll.Travelled;

            if (now < settle) continue;

            slowest = Math.Min(slowest, step);
            fastest = Math.Max(fastest, step);
        }

        return (slowest, fastest, scroll.Travelled, pushed);
    }

    [Fact]
    public void StartsFlatAndIdle()
    {
        var scroll = new WaveformScroll(Bars);

        Assert.Equal(Bars + 1, scroll.Bars.Length);
        Assert.True(scroll.IsIdle);
        Assert.Equal(0, scroll.Travelled, 6);
    }

    [Fact]
    public void LevelsScrollInNewestLast()
    {
        var scroll = new WaveformScroll(Bars);
        scroll.Push(0.2f);
        scroll.Push(0.4f);
        scroll.Push(0.6f);

        // Long enough to take all three, whatever the pacer decides.
        scroll.Advance(WaveformScroll.BarSeconds * 4);

        Assert.Equal(0.6f, scroll.Bars[^1]);
        Assert.Equal(0.4f, scroll.Bars[^2]);
        Assert.Equal(0.2f, scroll.Bars[^3]);
    }

    [Fact]
    public void BurstArrivalsScrollAtASteadyPace()
    {
        // The bug this replaced: a bar was shifted in the instant a level
        // arrived, so the waveform lurched two bars sideways every 100 ms and
        // stood still in between.
        var scroll = new WaveformScroll(Bars);
        var (slowest, fastest, _, _) = Run(scroll, seconds: 3.0);

        Assert.True(fastest < NominalStep * 1.35,
            $"a frame moved {fastest / NominalStep:0.00}x nominal");
        Assert.True(slowest > NominalStep * 0.65,
            $"a frame moved only {slowest / NominalStep:0.00}x nominal");
    }

    [Fact]
    public void KeepsUpWithTheAudioWithoutRunningAway()
    {
        // Over three seconds the scroll must consume very nearly what it was
        // given: faster and the waveform would keep inventing bars, slower and
        // the backlog would grow until it lagged the voice.
        var scroll = new WaveformScroll(Bars);
        var (_, _, travelled, pushed) = Run(scroll, seconds: 3.0);

        Assert.InRange(travelled, pushed - 4, pushed);
        Assert.InRange(scroll.Pending, 1, 4);
    }

    [Fact]
    public void SurvivesAHiccupInCaptureWithoutStalling()
    {
        var scroll = new WaveformScroll(Bars);
        Run(scroll, seconds: 1.0);

        // Nothing arrives for 150 ms: the scroll carries on rather than freezing.
        var before = scroll.Travelled;
        var slowest = double.MaxValue;
        var previous = before;

        for (var i = 0; i < 9; i++)
        {
            scroll.Advance(Frame);
            slowest = Math.Min(slowest, scroll.Travelled - previous);
            previous = scroll.Travelled;
        }

        Assert.True(slowest > NominalStep * 0.65,
            $"the scroll dropped to {slowest / NominalStep:0.00}x nominal during the gap");
        Assert.InRange(scroll.Travelled - before, 2.0, 4.0);
    }

    [Fact]
    public void RunsOutToFlatWhenLevelsStop()
    {
        var scroll = new WaveformScroll(Bars);
        Run(scroll, seconds: 1.0, level: 1.0f);

        Assert.False(scroll.IsIdle);

        // Let the levels already queued scroll in, so the newest bar is real.
        while (scroll.Pending > 0) scroll.Advance(Frame);
        Assert.Equal(1f, scroll.Bars[^1]);

        // Rather than stopping dead, the last bars decay as they scroll away.
        scroll.Advance(WaveformScroll.BarSeconds * 3);
        Assert.InRange(scroll.Bars[^1], 0.05f, 0.5f);

        // One full traverse later - a couple of seconds, easing off as the queue
        // stays empty - there is nothing left to draw and the scroll can stop.
        var elapsed = 0.0;

        while (!scroll.IsIdle && elapsed < 4.0)
        {
            scroll.Advance(Frame);
            elapsed += Frame;
        }

        Assert.True(scroll.IsIdle, $"still scrolling after {elapsed:0.0}s");
        Assert.InRange(elapsed, 1.0, 2.5);
    }

    [Fact]
    public void LongStallsResumeRatherThanTeleport()
    {
        var scroll = new WaveformScroll(Bars);
        Run(scroll, seconds: 1.0);

        // Two seconds with no frames at all - the window was hidden.
        var before = scroll.Travelled;
        scroll.Advance(2.0);

        Assert.InRange(scroll.Travelled - before, 0, 6);
    }

    [Fact]
    public void ABacklogCannotGrowWithoutBound()
    {
        var scroll = new WaveformScroll(Bars);
        for (var i = 0; i < 500; i++) scroll.Push(0.5f);

        Assert.Equal(Bars, scroll.Pending);
    }

    [Fact]
    public void LevelsAreClampedToTheDrawableRange()
    {
        var scroll = new WaveformScroll(Bars);
        scroll.Push(4f);
        scroll.Push(-2f);
        scroll.Advance(WaveformScroll.BarSeconds * 3);

        Assert.Equal(0f, scroll.Bars[^1]);
        Assert.Equal(1f, scroll.Bars[^2]);
    }

    [Fact]
    public void ClearReturnsToTheStartingState()
    {
        var scroll = new WaveformScroll(Bars);
        Run(scroll, seconds: 1.0, level: 1.0f);
        scroll.Clear();

        Assert.True(scroll.IsIdle);
        Assert.Equal(0, scroll.Pending);
        Assert.Equal(0, scroll.Travelled, 6);
        Assert.Equal(0, scroll.Phase, 6);
    }
}
