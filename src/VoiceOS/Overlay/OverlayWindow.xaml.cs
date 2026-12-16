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
    private Storyboard? _spinnerStoryboard;
    private DispatcherTimerBridge? _hideTimer;

    /// <summary>
    /// What the pill is currently showing. The dictation cycle needs it to tell
    /// a load it started from one that is already showing something else.
    /// </summary>
    public OverlayState State { get; private set; } = OverlayState.Hidden;

    /// <summary>How long one of the pill's contents takes to cross-fade.</summary>
    private static readonly Duration ContentFade = new(TimeSpan.FromSeconds(0.16));

    /// <summary>Which fade each element's Visibility is currently waiting on.</summary>
    private readonly Dictionary<UIElement, object> _fadeTokens = [];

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
        State = state;

        if (state == OverlayState.Error) ErrorText.Text = message ?? "Something went wrong";
        if (state == OverlayState.Listening)
        {
            Waveform.Reset();
            HintText.Text = VoiceOS.Input.GlobalShortcut.Shared.Current.Gesture;
        }

        SetShown(PreparePanel, state == OverlayState.Preparing);
        SetShown(Waveform, state == OverlayState.Listening);
        SetShown(Dots, state == OverlayState.Processing);
        SetShown(Check, state == OverlayState.Done);
        SetShown(ReadyPanel, state == OverlayState.Ready);
        SetShown(ErrorPanel, state == OverlayState.Error);
        SetShown(HintBubble, state == OverlayState.Listening);

        if (state == OverlayState.Processing) StartDots();
        else StopDots();

        if (state == OverlayState.Preparing) StartSpinner();
        else StopSpinner();
    }

    /// <summary>
    /// Turns the arc while the model loads. A load runs five to eleven seconds,
    /// which is long enough that a still pill reads as a hung one.
    /// </summary>
    private void StartSpinner()
    {
        if (_spinnerStoryboard != null) return;

        var turn = new DoubleAnimation(0, 360, TimeSpan.FromSeconds(0.9))
        {
            RepeatBehavior = RepeatBehavior.Forever
        };

        Storyboard.SetTarget(turn, Spinner);
        Storyboard.SetTargetProperty(turn,
            new PropertyPath("(UIElement.RenderTransform).(RotateTransform.Angle)"));

        _spinnerStoryboard = new Storyboard();
        _spinnerStoryboard.Children.Add(turn);
        _spinnerStoryboard.Begin();
    }

    private void StopSpinner()
    {
        _spinnerStoryboard?.Stop();
        _spinnerStoryboard = null;
    }

    /// <summary>
    /// Cross-fades one of the pill's contents in or out. Swapping Visibility
    /// outright made the waveform vanish mid-stroke the instant the key was
    /// released, which read as the animation breaking off rather than ending.
    /// </summary>
    private void SetShown(UIElement element, bool shown)
    {
        if (!shown && element.Visibility != Visibility.Visible) return;

        // Supersede any fade still running on this element, so its completion
        // cannot collapse something that has since been shown again.
        var token = new object();
        _fadeTokens[element] = token;

        // Read where the element actually is before clearing the animation that
        // put it there, or a fade interrupted half way would snap back first.
        var from = element.Visibility == Visibility.Visible ? element.Opacity : 0.0;

        element.BeginAnimation(UIElement.OpacityProperty, null);
        element.Opacity = from;

        if (shown) element.Visibility = Visibility.Visible;

        var fade = new DoubleAnimation(from, shown ? 1.0 : 0.0, ContentFade)
        {
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
        };

        if (!shown)
        {
            fade.Completed += (_, _) =>
            {
                if (_fadeTokens.TryGetValue(element, out var current) && current == token)
                {
                    element.Visibility = Visibility.Collapsed;
                }
            };
        }

        element.BeginAnimation(UIElement.OpacityProperty, fade);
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
            StopSpinner();
            Waveform.Reset();
            State = OverlayState.Hidden;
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
