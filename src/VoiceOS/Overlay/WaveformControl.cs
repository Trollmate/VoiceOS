using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace VoiceOS.Overlay;

/// <summary>
/// Scrolling bar waveform driven by live mic levels, newest on the right.
/// Port of the SwiftUI WaveformView: 26 capsule bars, 2.5 wide, 3 apart,
/// height max(3, level * 26), opacity 0.55 + 0.45 * level.
///
/// The bars slide continuously rather than hopping a whole bar each time a
/// level arrives; <see cref="WaveformScroll"/> owns that timing and this class
/// only draws what it holds, offset by the fraction of a bar it has travelled.
/// </summary>
public sealed class WaveformControl : Control
{
    public const int BarCount = 26;

    private const double BarWidth = 2.5;
    private const double BarGap = 3.0;
    private const double BarPitch = BarWidth + BarGap;
    private const double MaxBarHeight = 26.0;
    private const double MinBarHeight = 3.0;

    private readonly WaveformScroll _scroll = new(BarCount);

    private bool _hooked;
    private TimeSpan _lastFrame;

    /// <summary>
    /// Frozen brushes indexed by quantised opacity. DrawingContext retains the
    /// brush by reference, so a single mutated instance would paint every bar
    /// with whatever opacity was set last.
    /// </summary>
    private static readonly SolidColorBrush[] BrushCache = BuildBrushCache();

    public WaveformControl()
    {
        Width = BarCount * BarWidth + (BarCount - 1) * BarGap;
        Height = 28;
        IsHitTestVisible = false;

        // The bars either side of the visible run are mid-slide across the edge.
        ClipToBounds = true;

        // Once the pill hides this, there is nothing on screen left to animate.
        IsVisibleChanged += (_, _) => { if (!IsVisible) Reset(); };
        Unloaded += (_, _) => Unhook();
    }

    /// <summary>
    /// Queues a new bar height. The value is already normalised to 0..1 by
    /// <see cref="Audio.LevelMeter"/>; it is scrolled in on the render clock
    /// rather than the moment it arrives.
    /// </summary>
    public void PushLevel(float level)
    {
        _scroll.Push(level);
        Hook();
    }

    public void Reset()
    {
        Unhook();
        _scroll.Clear();
        InvalidateVisual();
    }

    // --- Render clock -----------------------------------------------------

    private void Hook()
    {
        if (_hooked) return;
        _hooked = true;
        _lastFrame = TimeSpan.Zero;
        CompositionTarget.Rendering += OnRendering;
    }

    private void Unhook()
    {
        if (!_hooked) return;
        _hooked = false;
        CompositionTarget.Rendering -= OnRendering;
    }

    private void OnRendering(object? sender, EventArgs e)
    {
        // Advance by real elapsed time so the scroll runs at the same speed on a
        // 60 Hz and a 144 Hz display. A per-frame constant would run 2.4x faster
        // on the latter.
        var now = e is RenderingEventArgs args ? args.RenderingTime : TimeSpan.Zero;

        var delta = _lastFrame == TimeSpan.Zero ? WaveformScroll.BarSeconds
                                                : (now - _lastFrame).TotalSeconds;
        _lastFrame = now;

        // Rendering can fire more than once for a frame; the repeat has no time
        // behind it and nothing to do.
        if (delta <= 0) return;

        _scroll.Advance(delta);
        InvalidateVisual();

        // Emptied out with nothing coming: stop burning a callback per frame.
        if (_scroll.IsIdle) Unhook();
    }

    // --- Drawing ----------------------------------------------------------

    private const int BrushSteps = 32;

    private static SolidColorBrush[] BuildBrushCache()
    {
        var brushes = new SolidColorBrush[BrushSteps + 1];

        for (var i = 0; i <= BrushSteps; i++)
        {
            var level = (double)i / BrushSteps;
            var brush = new SolidColorBrush(Colors.White) { Opacity = 0.55 + 0.45 * level };
            brush.Freeze();
            brushes[i] = brush;
        }

        return brushes;
    }

    protected override void OnRender(DrawingContext dc)
    {
        var bars = _scroll.Bars;
        var centreY = Height / 2;

        // Sliding the whole run left by the travelled fraction is what turns
        // twenty shifts a second into continuous motion.
        var offset = _scroll.Phase * BarPitch;

        for (var i = 0; i < bars.Length; i++)
        {
            var x = i * BarPitch - offset;
            if (x + BarWidth < 0 || x > Width) continue;

            var level = Math.Clamp(bars[i], 0f, 1f);
            var barHeight = Math.Max(MinBarHeight, level * MaxBarHeight);

            var brush = BrushCache[(int)Math.Round(level * BrushSteps)];

            var rect = new Rect(x, centreY - barHeight / 2, BarWidth, barHeight);
            // Fully rounded ends, matching SwiftUI's Capsule.
            dc.DrawRoundedRectangle(brush, null, rect, BarWidth / 2, BarWidth / 2);
        }
    }
}
