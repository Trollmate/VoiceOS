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
    private ShortcutRouter? _router;
    private DictationController? _controller;
    private OverlayWindow? _overlay;
    private DashboardWindow? _dashboard;
    private static Mutex? _instanceMutex;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        // One instance only - a second could not register the shortcut anyway,
        // and would only confuse matters by trying.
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

        // One registered shortcut instead of watching the keyboard.
        var shortcut = GlobalShortcut.Shared;
        shortcut.Start(KeyCombination.Parse(Settings.Current.Shortcut));
        _router = new ShortcutRouter(shortcut, _controller);

        _tray = new TrayIconController();
        _tray.DashboardRequested += ShowDashboard;
        _tray.SettingsRequested += () => ShowDashboard(settings: true);
        _tray.QuitRequested += Shutdown;

        // If this copy is running, this is the copy that should start with
        // Windows; an entry left pointing at an older location is repointed.
        StartupRegistration.RepairIfStale();

        // Load the model now rather than during the user's first dictation,
        // which used to stall for the best part of fifteen seconds after they
        // released the key. Delayed a little so it does not compete with
        // everything else starting up, and it runs at a lowered priority.
        Whisper.WhisperServer.Shared.Prewarm(TimeSpan.FromSeconds(3));

        // The voice that reads AI replies aloud, if it is installed and on.
        // Later still, and it loads its model only when first asked to speak.
        Voice.VoiceService.Shared.Apply(TimeSpan.FromSeconds(5));

        Log.Write($"VoiceOS {Setup.Updater.CurrentVersion} started. Shortcut: {shortcut.Current.Label}");

        // Without a model nothing works, so a new install opens straight on the
        // model choice, preselected for this PC.
        var needsModel = Whisper.WhisperServer.Locate(Settings.Current.Model) == null;
        if (needsModel)
        {
            Settings.Current.Model = Setup.ModelCatalog.Models.FirstOrDefault(m => Whisper.WhisperServer.Locate(m.File) != null)?.File
                                     ?? Setup.ModelCatalog.Recommend(Setup.Downloads.DetectHardware()).Model.File;
            Settings.Current.Save();
        }

        if (needsModel || e.Args.Contains("--settings")) ShowDashboard(settings: true);
        else if (shortcut.Problem is { } problem)
        {
            // Without its shortcut nothing can be dictated; say so and where to fix it.
            _tray.ShowBalloon("Choose another shortcut", problem);
            ShowDashboard(settings: true);
        }
        else if (!Setup.Downloads.GpuPackInstalled && Interop.GpuMemory.FreeMebibytes() != null)
            _tray.ShowBalloon("VoiceOS is running on the CPU",
                "Your NVIDIA GPU can make it much faster: Dashboard > Settings > GPU acceleration > Download.");
        else if (e.Args.Contains("--dashboard")) ShowDashboard();

        _ = CheckForUpdateAsync();
    }

    private static async Task CheckForUpdateAsync()
    {
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(20));
            if (await Setup.Updater.CheckAsync() is { } update) await OfferUpdateAsync(update);
        }
        catch (Exception ex)
        {
            Log.Write($"Update check failed: {ex.Message}");
        }
    }

    private static bool _offering;

    /// <summary>Asks, then downloads the verified installer, runs it silently and exits so it can replace the files.</summary>
    internal static async Task OfferUpdateAsync(Setup.UpdateInfo update)
    {
        if (_offering) return;
        _offering = true;
        try
        {
            var answer = MessageBox.Show(
                $"VoiceOS {update.Version} is available (you have {Setup.Updater.CurrentVersion}).\n\nUpdate now? VoiceOS restarts by itself afterwards.",
                "VoiceOS update", MessageBoxButton.YesNo, MessageBoxImage.Information);
            if (answer != MessageBoxResult.Yes) return;

            var app = (App)Current;
            app._tray?.ShowBalloon("Downloading update", $"VoiceOS {update.Version} installs when the download is done.");
            var setup = await Setup.Updater.DownloadAsync(update, null);

            // The installer refuses to run while this mutex exists.
            _instanceMutex?.Dispose();
            _instanceMutex = null;
            System.Diagnostics.Process.Start(setup, "/SILENT /SUPPRESSMSGBOXES /NORESTART");
            app.Shutdown();
        }
        catch (Exception ex)
        {
            Log.Write($"Update failed: {ex}");
            MessageBox.Show($"The update could not be installed:\n{ex.Message}", "VoiceOS update",
                MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally
        {
            _offering = false;
        }
    }

    private void ShowDashboard() => ShowDashboard(false);

    private void ShowDashboard(bool settings)
    {
        Dispatcher.Invoke(() =>
        {
            if (_dashboard == null || !_dashboard.IsLoaded)
            {
                _dashboard = new DashboardWindow();
                _dashboard.Closed += (_, _) => _dashboard = null;
            }
            if (settings) _dashboard.ShowSettings();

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
        _router?.Dispose();
        GlobalShortcut.Shared.Dispose();
        _controller?.Dispose();
        _tray?.Dispose();
        Whisper.WhisperServer.Shared.Dispose();
        Voice.VoiceService.Shared.Dispose();
        _instanceMutex?.Dispose();
        base.OnExit(e);
    }
}
