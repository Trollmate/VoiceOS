using System.Windows;
using System.Windows.Threading;
using VoiceOS.Core;
using VoiceOS.Dashboard;
using VoiceOS.Data;
using VoiceOS.Input;
using VoiceOS.Overlay;
using VoiceOS.Tray;

namespace VoiceOS;

public partial class App : Application
{
    private TrayIconController? _tray;
    private LowLevelKeyboardHook? _hook;
    private DictationController? _controller;
    private OverlayWindow? _overlay;
    private DashboardWindow? _dashboard;
    private static Mutex? _instanceMutex;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        // One instance only - two keyboard hooks would double every dictation.
        _instanceMutex = new Mutex(true, @"Global\VoiceOS.SingleInstance", out var isFirst);
        if (!isFirst)
        {
            MessageBox.Show("VoiceOS is already running - look for the tray icon.",
                "VoiceOS", MessageBoxButton.OK, MessageBoxImage.Information);
            Shutdown();
            return;
        }

        DispatcherUnhandledException += OnUnhandledException;
        AppDomain.CurrentDomain.UnhandledException += (_, args) =>
            Log.Write($"Fatal: {args.ExceptionObject}");

        _overlay = new OverlayWindow();

        _controller = new DictationController(_overlay);

        _hook = new LowLevelKeyboardHook();
        _hook.KeyDown += () => _controller.StartListening();
        _hook.KeyUp += () => _controller.StopAndTranscribe();
        _hook.Cancel += () => _controller.Cancel();
        _hook.Start();

        _tray = new TrayIconController();
        _tray.DashboardRequested += ShowDashboard;
        _tray.QuitRequested += Shutdown;

        // If this copy is running, this is the copy that should start with
        // Windows; an entry left pointing at an older location is repointed.
        StartupRegistration.RepairIfStale();

        // Load the model now rather than during the user's first dictation,
        // which used to stall for the best part of fifteen seconds after they
        // released the key. Delayed a little so it does not compete with
        // everything else starting up, and it runs at a lowered priority.
        Whisper.WhisperServer.Shared.Prewarm(TimeSpan.FromSeconds(3));

        Log.Write($"VoiceOS started. Hotkey: {Settings.Current.Hotkey.Label()}");

        if (e.Args.Contains("--dashboard")) ShowDashboard();
    }

    private void ShowDashboard()
    {
        Dispatcher.Invoke(() =>
        {
            if (_dashboard == null || !_dashboard.IsLoaded)
            {
                _dashboard = new DashboardWindow();
                _dashboard.Closed += (_, _) => _dashboard = null;
            }

            _dashboard.Show();
            if (_dashboard.WindowState == WindowState.Minimized)
                _dashboard.WindowState = WindowState.Normal;
            _dashboard.Activate();
        });
    }

    private void OnUnhandledException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        Log.Write($"Unhandled UI exception: {e.Exception}");
        _tray?.ShowBalloon("VoiceOS hit an error", e.Exception.Message);
        e.Handled = true;
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _hook?.Dispose();
        _controller?.Dispose();
        _tray?.Dispose();
        Whisper.WhisperServer.Shared.Dispose();
        _instanceMutex?.Dispose();
        base.OnExit(e);
    }
}
