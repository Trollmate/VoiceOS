using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace VoiceOS.Overlay;

/// <summary>
/// Scrolling bar waveform driven by live mic levels, newest on the right.
/// Port of the SwiftUI WaveformView: 26 capsule bars, 2.5 wide, 3 apart,
/// height max(3, level * 26), opacity 0.55 + 0.45 * level.
///
/// Incoming levels arrive at 20 Hz. Drawing them directly made every bar snap
/// to its new height, which read as harsh. Instead each bar eases toward its
/// target on the render clock, so motion stays smooth regardless of how often
/// levels arrive or how fast the display refreshes.
/// </summary>
public sealed class WaveformControl : Control
{
    public const int BarCount = 26;
    private const double BarWidth = 2.5;
    private const double BarGap = 3.0;
    private const double MaxBarHeight = 26.0;
    private const double MinBarHeight = 3.0;

    /// <summary>
    /// Easing time constant, seconds. A bar covers ~63% of the distance to its
    /// target in this long, and is visually settled after roughly three of them.
    /// Larger is smoother and lazier; smaller is snappier and harsher.
    /// </summary>
    private const double SmoothingTau = 0.11;

    /// <summary>Below this the bar is treated as having arrived, ending the easing.</summary>
    private const double SettleThreshold = 0.002;

    /// <summary>Where each bar is heading.</summary>
    private readonly float[] _targets = new float[BarCount];

    /// <summary>Where each bar is drawn right now.</summary>
    private readonly float[] _display = new float[BarCount];

    /// <summary>
    /// Frozen brushes indexed by quantised opacity. DrawingContext retains the
    /// brush by reference, so a single mutated instance would paint every bar
    /// with whatever opacity was set last.
    /// </summary>
    private static readonly SolidColorBrush[] BrushCache = BuildBrushCache();

    private bool _hooked;
    private TimeSpan _lastFrame;

    public WaveformControl()
    {
        Width = BarCount * BarWidth + (BarCount - 1) * BarGap;
        Height = 28;
        IsHitTestVisible = false;
        Unloaded += (_, _) => Unhook();
    }

    /// <summary>
    /// Shifts a new bar height in from the right. The value is already
    /// normalised to 0..1 by <see cref="Audio.LevelMeter"/>. The bars ease
    /// toward it rather than jumping.
    /// </summary>
    public void PushLevel(float level)
    {
        Array.Copy(_targets, 1, _targets, 0, BarCount - 1);
        _targets[BarCount - 1] = Math.Clamp(level, 0f, 1f);

        // Shift what's drawn too, so the scroll itself stays in step; only the
        // newest bar has to travel, growing out of the previous value.
        Array.Copy(_display, 1, _display, 0, BarCount - 1);

        Hook();
    }

    public void Reset()
    {
        Array.Clear(_targets);
        Array.Clear(_display);
        Unhook();
        InvalidateVisual();
    }

    // --- Easing -----------------------------------------------------------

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
        // Step by real elapsed time so the easing looks identical on a 60 Hz and
        // a 144 Hz display. A per-frame constant would run 2.4x faster on the latter.
        var now = e is RenderingEventArgs args ? args.RenderingTime : TimeSpan.Zero;

        var delta = _lastFrame == TimeSpan.Zero ? 1.0 / 60 : (now - _lastFrame).TotalSeconds;
        _lastFrame = now;

        // A long stall (window hidden, machine busy) shouldn't teleport the bars.
        delta = Math.Clamp(delta, 0, 0.1);

        var factor = 1.0 - Math.Exp(-delta / SmoothingTau);
        var moved = false;

        for (var i = 0; i < BarCount; i++)
        {
            var difference = _targets[i] - _display[i];

            if (Math.Abs(difference) < SettleThreshold)
            {
                if (_display[i] != _targets[i])
                {
                    _display[i] = _targets[i];
                    moved = true;
                }
                continue;
            }

            _display[i] += (float)(difference * factor);
            moved = true;
        }

        if (moved) InvalidateVisual();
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
        var centreY = Height / 2;

        for (var i = 0; i < BarCount; i++)
        {
            var level = Math.Clamp(_display[i], 0f, 1f);
            var barHeight = Math.Max(MinBarHeight, level * MaxBarHeight);
            var x = i * (BarWidth + BarGap);
            var y = centreY - barHeight / 2;

            var brush = BrushCache[(int)Math.Round(level * BrushSteps)];

            var rect = new Rect(x, y, BarWidth, barHeight);
            // Fully rounded ends, matching SwiftUI's Capsule.
            dc.DrawRoundedRectangle(brush, null, rect, BarWidth / 2, BarWidth / 2);
        }
    }
}
