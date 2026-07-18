using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using static VoiceOS.Interop.NativeMethods;

namespace VoiceOS.Overlay;

/// <summary>
/// Borderless floating pill pinned bottom-centre of the active screen.
/// Port of Overlay.swift (NSPanel + SwiftUI).
///
/// The window must never take focus - if it did, the synthetic Ctrl+V would
/// land here instead of the app the user was typing in.
/// </summary>
public partial class OverlayWindow : Window
{
    private Storyboard? _dotsStoryboard;
    private DispatcherTimerBridge? _hideTimer;

    public OverlayWindow()
    {
        InitializeComponent();
        SourceInitialized += OnSourceInitialized;
    }

    private void OnSourceInitialized(object? sender, EventArgs e)
    {
        var handle = new WindowInteropHelper(this).Handle;
        var style = GetWindowLong(handle, GWL_EXSTYLE);
        SetWindowLong(handle, GWL_EXSTYLE,
            style | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW);
    }

    // --- Public API -------------------------------------------------------

    public void ShowState(OverlayState state, string? message = null)
    {
        CancelPendingHide();
        ApplyState(state, message);
        PositionOnActiveScreen();

        if (!IsVisible)
        {
            Opacity = 0;
            Show();
        }

        Animate(Opacity, 1.0, 0.18);
    }

    public void UpdateState(OverlayState state, string? message = null)
    {
        CancelPendingHide();
        ApplyState(state, message);
    }

    public void PushLevel(float level) => Waveform.PushLevel(level);

    public void HideAfter(double seconds = 0)
    {
        CancelPendingHide();

        if (seconds <= 0)
        {
            FadeOut();
            return;
        }

        _hideTimer = DispatchAfter(seconds, FadeOut);
    }

    // --- State ------------------------------------------------------------

    private void ApplyState(OverlayState state, string? message)
    {
        Waveform.Visibility = state == OverlayState.Listening ? Visibility.Visible : Visibility.Collapsed;
        Dots.Visibility = state == OverlayState.Processing ? Visibility.Visible : Visibility.Collapsed;
        Check.Visibility = state == OverlayState.Done ? Visibility.Visible : Visibility.Collapsed;
        ErrorPanel.Visibility = state == OverlayState.Error ? Visibility.Visible : Visibility.Collapsed;

        if (state == OverlayState.Error) ErrorText.Text = message ?? "Something went wrong";
        if (state == OverlayState.Listening) Waveform.Reset();

        if (state == OverlayState.Processing) StartDots();
        else StopDots();
    }

    /// <summary>
    /// Three dots pulsing between scale 0.55 and 1.0 over 0.45 s, staggered by
    /// 0.15 s, repeating - the SwiftUI ProcessingDots animation.
    /// </summary>
    private void StartDots()
    {
        StopDots();
        _dotsStoryboard = new Storyboard { RepeatBehavior = RepeatBehavior.Forever, AutoReverse = true };

        var dots = new[] { Dot0, Dot1, Dot2 };
        for (var i = 0; i < dots.Length; i++)
        {
            var delay = TimeSpan.FromSeconds(i * 0.15);
            var duration = TimeSpan.FromSeconds(0.45);
            var ease = new SineEase { EasingMode = EasingMode.EaseInOut };

            foreach (var property in new[] { "(UIElement.RenderTransform).(ScaleTransform.ScaleX)",
                                             "(UIElement.RenderTransform).(ScaleTransform.ScaleY)" })
            {
                var scale = new DoubleAnimation(0.55, 1.0, duration)
                {
                    BeginTime = delay,
                    EasingFunction = ease
                };
                Storyboard.SetTarget(scale, dots[i]);
                Storyboard.SetTargetProperty(scale, new PropertyPath(property));
                _dotsStoryboard.Children.Add(scale);
            }

            var opacity = new DoubleAnimation(0.4, 1.0, duration)
            {
                BeginTime = delay,
                EasingFunction = ease
            };
            Storyboard.SetTarget(opacity, dots[i]);
            Storyboard.SetTargetProperty(opacity, new PropertyPath(nameof(Ellipse.Opacity)));
            _dotsStoryboard.Children.Add(opacity);
        }

        _dotsStoryboard.Begin();
    }

    private void StopDots()
    {
        _dotsStoryboard?.Stop();
        _dotsStoryboard = null;
    }

    // --- Visibility -------------------------------------------------------

    private void FadeOut()
    {
        if (!IsVisible) return;

        var fade = new DoubleAnimation(Opacity, 0.0, TimeSpan.FromSeconds(0.25));
        fade.Completed += (_, _) =>
        {
            Hide();
            StopDots();
            Waveform.Reset();
        };
        BeginAnimation(OpacityProperty, fade);
    }

    private void Animate(double from, double to, double seconds)
    {
        BeginAnimation(OpacityProperty, new DoubleAnimation(from, to, TimeSpan.FromSeconds(seconds)));
    }

    private void CancelPendingHide()
    {
        _hideTimer?.Cancel();
        _hideTimer = null;
        BeginAnimation(OpacityProperty, null);
        Opacity = IsVisible ? 1 : 0;
    }

    /// <summary>
    /// Positions bottom-centre of the working area of the screen containing the
    /// cursor, so the pill follows the user across monitors.
    /// </summary>
    private void PositionOnActiveScreen()
    {
        var cursor = System.Windows.Forms.Cursor.Position;
        var screen = System.Windows.Forms.Screen.FromPoint(cursor);
        var area = screen.WorkingArea;

        // WorkingArea is in physical pixels; convert to WPF device-independent units.
        var source = PresentationSource.FromVisual(this);
        var scaleX = source?.CompositionTarget?.TransformToDevice.M11 ?? 1.0;
        var scaleY = source?.CompositionTarget?.TransformToDevice.M22 ?? 1.0;

        var areaWidth = area.Width / scaleX;
        var areaHeight = area.Height / scaleY;
        var areaLeft = area.Left / scaleX;
        var areaTop = area.Top / scaleY;

        Left = areaLeft + (areaWidth - Width) / 2;
        Top = areaTop + areaHeight - Height;
    }

    private static DispatcherTimerBridge DispatchAfter(double seconds, Action action)
    {
        var bridge = new DispatcherTimerBridge();
        bridge.Start(seconds, action);
        return bridge;
    }
}

/// <summary>Cancellable one-shot dispatcher timer.</summary>
internal sealed class DispatcherTimerBridge
{
    private System.Windows.Threading.DispatcherTimer? _timer;

    public void Start(double seconds, Action action)
    {
        _timer = new System.Windows.Threading.DispatcherTimer
        {
            Interval = TimeSpan.FromSeconds(seconds)
        };
        _timer.Tick += (_, _) =>
        {
            Cancel();
            action();
        };
        _timer.Start();
    }

    public void Cancel()
    {
        _timer?.Stop();
        _timer = null;
    }
}
