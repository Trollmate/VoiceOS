using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace VoiceOS.Overlay;

/// <summary>
/// Scrolling bar waveform driven by live mic levels, newest on the right.
/// Port of the SwiftUI WaveformView: 26 capsule bars, 2.5 wide, 3 apart,
/// height max(3, level * 26), opacity 0.55 + 0.45 * level.
/// </summary>
public sealed class WaveformControl : Control
{
    public const int BarCount = 26;
    private const double BarWidth = 2.5;
    private const double BarGap = 3.0;
    private const double MaxBarHeight = 26.0;
    private const double MinBarHeight = 3.0;

    private readonly float[] _levels = new float[BarCount];

    public WaveformControl()
    {
        Width = BarCount * BarWidth + (BarCount - 1) * BarGap;
        Height = 28;
        IsHitTestVisible = false;
    }

    /// <summary>
    /// Shifts a new level in from the right. Applies the same perceptual boost
    /// as the macOS build: mic RMS for speech sits around 0.01-0.2.
    /// </summary>
    public void PushLevel(float raw)
    {
        var boosted = (float)Math.Min(1.0, Math.Pow(raw * 14.0, 0.7));
        Array.Copy(_levels, 1, _levels, 0, BarCount - 1);
        _levels[BarCount - 1] = boosted;
        InvalidateVisual();
    }

    public void Reset()
    {
        Array.Clear(_levels);
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext dc)
    {
        var centreY = Height / 2;

        for (var i = 0; i < BarCount; i++)
        {
            var level = _levels[i];
            var barHeight = Math.Max(MinBarHeight, level * MaxBarHeight);
            var x = i * (BarWidth + BarGap);
            var y = centreY - barHeight / 2;

            var brush = new SolidColorBrush(Color.FromRgb(255, 255, 255))
            {
                Opacity = 0.55 + 0.45 * level
            };
            brush.Freeze();

            var rect = new Rect(x, y, BarWidth, barHeight);
            // Fully rounded ends, matching SwiftUI's Capsule.
            dc.DrawRoundedRectangle(brush, null, rect, BarWidth / 2, BarWidth / 2);
        }
    }
}
