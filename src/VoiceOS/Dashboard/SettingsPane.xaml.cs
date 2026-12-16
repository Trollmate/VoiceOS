using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using VoiceOS.Audio;
using VoiceOS.Data;
using VoiceOS.Input;
using VoiceOS.Setup;
using VoiceOS.Tray;
using VoiceOS.Voice;
using VoiceOS.Whisper;

namespace VoiceOS.Dashboard;

public partial class SettingsPane : UserControl
{
    private static readonly ModelInfo[] Models = ModelCatalog.Models;

    private static readonly Lazy<HardwareInfo> Hardware = new(Downloads.DetectHardware);

    /// <summary>One download at a time, shared by every copy of this pane.</summary>
    private static Task? _download;

    /// <summary>
    /// True while the pane fills its own controls, so their change handlers do
    /// not save what was only being displayed. Starts true: a slider fires its
    /// first ValueChanged while the XAML is still loading.
    /// </summary>
    private bool _loading = true;

    public SettingsPane()
    {
        InitializeComponent();
        Refresh();

        // Recording a shortcut ends if the pane loses the keyboard or closes,
        // so the real shortcut is never left switched off.
        IsKeyboardFocusWithinChanged += (_, e) =>
        {
            if (e.NewValue is false) CancelShortcutRecording();
        };
        Unloaded += (_, _) => CancelShortcutRecording();
    }

    public void Refresh()
    {
        _loading = true;

        if (!_recordingShortcut) ShowShortcut();

        LoadDevices();

        LanguageBox.ItemsSource = TrayIconController.Languages.Select(l => l.Title).ToList();
        LanguageBox.SelectedIndex = Math.Max(0,
            Array.FindIndex(TrayIconController.Languages, l => l.Code == Settings.Current.Language));

        var pc = Hardware.Value;
        var advice = ModelCatalog.Recommend(pc);
        HardwareText.Text = $"{pc.CpuName} · {pc.Threads} threads · {pc.RamGb:0} GB RAM · " +
                            (pc.GpuName != null ? $"{pc.GpuName}, {pc.VramMb / 1024.0:0.#} GB VRAM" : "no NVIDIA GPU");
        RecommendationText.Text = $"Recommended: {advice.Model.Name}. {advice.Reason}";

        ModelBox.ItemsSource = Models.Select(m =>
            $"{m.Name} ({m.SizeLabel}){(m == advice.Model ? " ★" : "")}{(WhisperServer.Locate(m.File) != null ? " ✓" : "")}").ToList();
        var modelIndex = Array.FindIndex(Models, m => m.File == Settings.Current.Model);
        ModelBox.SelectedIndex = modelIndex >= 0 ? modelIndex : Array.IndexOf(Models, advice.Model);

        VersionText.Text = $"VoiceOS {Updater.CurrentVersion}";

        StartupCheck.IsChecked = StartupRegistration.IsEnabled;

        UpdateRuntimeStatus();

        _loading = false;

        _ = RefreshVoiceAsync();
    }

    /// <summary>
    /// Fills the device list. If the saved device is gone (unplugged since it
    /// was chosen) the selection falls back to "System default" and says so,
    /// rather than silently pointing at nothing.
    /// </summary>
    private void LoadDevices()
    {
        var devices = AudioDevices.List();
        DeviceBox.ItemsSource = devices;
        DeviceBox.DisplayMemberPath = nameof(AudioInputDevice.Name);

        var savedId = Settings.Current.InputDeviceId;
        var index = devices.FindIndex(d => d.Id == savedId);

        if (index < 0)
        {
            DeviceCaption.Text = "Previously selected microphone is unavailable — using the system default.";
            DeviceBox.SelectedIndex = 0;
            return;
        }

        DeviceBox.SelectedIndex = index;
        DeviceCaption.Text = devices.Count > 1
            ? "Which microphone to record from."
            : "Only one microphone detected.";
    }

    private void OnDeviceChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || DeviceBox.SelectedItem is not AudioInputDevice device) return;

        Settings.Current.InputDeviceId = device.Id;
        Settings.Current.Save();

        DeviceCaption.Text = device.IsSystemDefault
            ? "Following the Windows default microphone."
            : $"Recording from {device.Name}.";
    }

    private void OnRefreshDevices(object sender, RoutedEventArgs e)
    {
        _loading = true;
        LoadDevices();
        _loading = false;
    }

    private void UpdateRuntimeStatus()
    {
        var runtimeDir = WhisperServer.UsesGpuPack ? Downloads.GpuPackDirectory : WhisperServer.RuntimeDirectory;
        var model = ModelCatalog.Find(Settings.Current.Model);
        var modelPresent = WhisperServer.Locate(Settings.Current.Model) != null;
        var busy = _download is { IsCompleted: false };

        ModelCaption.Text = modelPresent
            ? $"Installed and ready. {model?.Note}"
            : $"Not downloaded yet ({model?.SizeLabel}). {model?.Note}";
        ModelDownload.Visibility = modelPresent || model == null ? Visibility.Collapsed : Visibility.Visible;
        ModelDownload.IsEnabled = !busy;

        // The GPU pack only means something with an NVIDIA card to run it.
        var gpu = Hardware.Value.GpuName != null;
        GpuRow.Visibility = GpuDivider.Visibility = gpu ? Visibility.Visible : Visibility.Collapsed;
        GpuCaption.Text = Downloads.GpuPackInstalled
            ? "Installed: whisper runs on your NVIDIA GPU."
            : $"Runs whisper on your GPU, many times faster. One-time download ({Downloads.GpuPackBytes / 1e6:0} MB) of the official whisper.cpp CUDA build.";
        GpuDownload.Visibility = Downloads.GpuPackInstalled ? Visibility.Collapsed : Visibility.Visible;
        GpuDownload.IsEnabled = !busy;
        VoiceDownload.IsEnabled = !busy;

        RuntimeStatus.Text = WhisperServer.Locate("whisper-server.exe") != null
            ? $"whisper-server.exe found in {runtimeDir}"
            : "whisper-server.exe missing. Reinstall VoiceOS.";
    }

    private void OnDownloadModel(object sender, RoutedEventArgs e)
    {
        if (ModelCatalog.Find(Settings.Current.Model) is { } model)
            RunDownload($"{model.Name}", (progress, ct) => Downloads.DownloadModelAsync(model, progress, ct),
                DownloadProgress, WhisperServer.Shared.Reload);
    }

    // Whatever is running was started without the new file, hence the reload.
    private void OnDownloadGpuPack(object sender, RoutedEventArgs e) =>
        RunDownload("GPU acceleration", Downloads.DownloadGpuPackAsync, DownloadProgress, WhisperServer.Shared.Reload);

    /// <summary>
    /// Runs one download at a time, with its progress on <paramref name="bar"/>,
    /// and calls <paramref name="onDone"/> once it has arrived and been verified.
    /// </summary>
    private async void RunDownload(string what, Func<IProgress<double>, CancellationToken, Task> work,
                                   System.Windows.Controls.ProgressBar bar, Action onDone)
    {
        if (_download is { IsCompleted: false }) return;

        bar.Value = 0;
        bar.Visibility = Visibility.Visible;
        var progress = new Progress<double>(p => bar.Value = p);
        _download = work(progress, CancellationToken.None);
        UpdateRuntimeStatus();

        try
        {
            await _download;
            onDone();
        }
        catch (Exception ex)
        {
            Log.Write($"{what} download failed: {ex}");
            MessageBox.Show($"{what} could not be downloaded:\n{ex.Message}\n\nCheck the connection and try again.",
                "VoiceOS", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally
        {
            bar.Visibility = Visibility.Collapsed;
            Refresh();
        }
    }

    // --- Shortcut ---------------------------------------------------------

    private static readonly Brush ProblemBrush = new SolidColorBrush(Color.FromRgb(0xF5, 0xC2, 0x42));

    /// <summary>"Change" was clicked and the next key combination becomes the shortcut.</summary>
    private bool _recordingShortcut;

    private void ShowShortcut(string? note = null)
    {
        var shortcut = GlobalShortcut.Shared;
        ShortcutText.Text = shortcut.Current.Label;
        ShortcutButton.Content = "Change";

        var problem = note ?? shortcut.Problem;
        ShowShortcutCaption(problem ?? shortcut.Current.Gesture, isProblem: problem != null);
    }

    private void ShowShortcutCaption(string text, bool isProblem)
    {
        ShortcutCaption.Text = text;
        ShortcutCaption.Foreground = isProblem ? ProblemBrush : (Brush)FindResource("TextSecondary");
    }

    private void OnChangeShortcut(object sender, RoutedEventArgs e)
    {
        if (_recordingShortcut)
        {
            CancelShortcutRecording();
            return;
        }

        // The current shortcut is let go meanwhile, so pressing it records it
        // rather than starting a dictation.
        _recordingShortcut = true;
        GlobalShortcut.Shared.Suspend();

        ShortcutText.Text = "Press keys…";
        ShortcutButton.Content = "Cancel";
        ShowShortcutCaption("Press the new combination. Esc cancels.", isProblem: false);
        ShortcutButton.Focus();
    }

    private void CancelShortcutRecording()
    {
        if (!_recordingShortcut) return;
        _recordingShortcut = false;
        GlobalShortcut.Shared.Resume();
        ShowShortcut();
    }

    protected override void OnPreviewKeyDown(System.Windows.Input.KeyEventArgs e)
    {
        if (!_recordingShortcut)
        {
            base.OnPreviewKeyDown(e);
            return;
        }

        // Every key goes to the recorder, not to the focused button.
        e.Handled = true;

        // With Alt down WPF reports the key as System and the real one separately.
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or
            Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin)
        {
            return; // a modifier on its own: wait for the key that completes it
        }

        var modifiers = Keyboard.Modifiers;
        if (key == Key.Escape && modifiers == ModifierKeys.None)
        {
            CancelShortcutRecording();
            return;
        }

        var combination = KeyCombination.FromKeyPress(
            KeyInterop.VirtualKeyFromKey(key),
            ctrl: modifiers.HasFlag(ModifierKeys.Control),
            alt: modifiers.HasFlag(ModifierKeys.Alt),
            shift: modifiers.HasFlag(ModifierKeys.Shift),
            win: modifiers.HasFlag(ModifierKeys.Windows));

        if (combination == null)
        {
            ShowShortcutCaption("That key cannot be used. End it with a letter, digit, F-key, Space, " +
                                "Insert, Home, End, Page Up or Page Down.", isProblem: true);
            return;
        }

        if (!combination.IsAllowed)
        {
            ShowShortcutCaption($"{combination.Label} alone would stop that key from typing. " +
                                "Add Ctrl, Alt or Win; only F-keys may stand alone.", isProblem: true);
            return;
        }

        // Registering it either takes, or puts the previous one back.
        _recordingShortcut = false;
        var refusal = GlobalShortcut.Shared.TryChange(combination);
        if (refusal == null)
        {
            Settings.Current.Shortcut = combination.SettingsName;
            Settings.Current.Save();
        }

        ShowShortcut(refusal);
    }

    // --- Voice ------------------------------------------------------------

    private const string TestSentence = "This is the VoiceOS voice, running entirely on your own computer.";

    private const string TryHint = "Copy any AI's answer and play it here. Starting a dictation stops it.";

    /// <summary>
    /// Fills the voice section. Settings show at once; whether the voice is
    /// downloaded and Claude Code connected means running the voice program,
    /// so those follow a moment later, off the interface thread.
    /// </summary>
    private async Task RefreshVoiceAsync()
    {
        try
        {
            ShowVoice(VoiceService.Shared.Installed);

            var installed = await VoiceService.Shared.IsInstalledAsync();
            ShowVoice(installed);
            if (!installed) return;

            ShowClaude(await VoiceService.IsClaudeConnectedAsync());
            await ShowVoiceStatusAsync();
        }
        catch (Exception ex)
        {
            Log.Write($"Voice settings could not be shown: {ex.Message}");
        }
    }

    /// <summary>Download button until the voice is installed, its settings after. Null means not checked yet.</summary>
    private void ShowVoice(bool? installed)
    {
        var wasLoading = _loading;
        _loading = true;
        try
        {
            var program = VoiceService.ProgramPath != null;

            VoiceDownloadRow.Visibility = installed == true ? Visibility.Collapsed : Visibility.Visible;
            VoiceDownload.Visibility = program && installed == false ? Visibility.Visible : Visibility.Collapsed;
            VoiceDownload.IsEnabled = _download is not { IsCompleted: false };
            VoiceDownloadCaption.Text = !program
                ? "The voice program is missing. Reinstall VoiceOS."
                : installed == null
                    ? "Checking…"
                    : "Your AI's answers, spoken by Kokoro on this PC. Nothing is sent anywhere.";

            VoiceControls.Visibility = installed == true ? Visibility.Visible : Visibility.Collapsed;
            if (installed != true) return;

            var settings = Settings.Current;
            VoiceOnCheck.IsChecked = settings.VoiceEnabled;

            VoiceBox.ItemsSource = VoiceProtocol.Voices.Select(v => v.Label).ToList();
            VoiceBox.SelectedIndex = Math.Max(0, Array.FindIndex(VoiceProtocol.Voices, v => v.Id == settings.VoiceName));

            VoiceSpeedSlider.Value = settings.VoiceSpeed;
            VoiceSpeedText.Text = SpeedLabel(settings.VoiceSpeed);

            SpeakRepliesCheck.IsChecked = settings.SpeakReplies;

            // Speaking needs the voice running, which "Voice on" decides.
            SpeakRepliesCheck.IsEnabled = settings.VoiceEnabled;
            TestVoiceButton.IsEnabled = settings.VoiceEnabled;
            SpeakClipboardButton.IsEnabled = settings.VoiceEnabled;
            if (!settings.VoiceEnabled) VoiceStatusText.Text = "Off. Nothing is spoken.";
        }
        finally
        {
            _loading = wasLoading;
        }
    }

    private void ShowClaude(bool connected)
    {
        ClaudeButton.Tag = connected;
        ClaudeButton.Content = connected ? "Disconnect" : "Connect Claude Code";
        ClaudeCaption.Text = connected
            ? "Claude Code is connected."
            : "Takes effect in Claude Code sessions started after connecting.";
    }

    private async Task ShowVoiceStatusAsync()
    {
        if (!Settings.Current.VoiceEnabled)
        {
            VoiceStatusText.Text = "Off. Nothing is spoken.";
            return;
        }

        var status = await VoiceService.Shared.StatusAsync();
        if (status == null)
        {
            VoiceStatusText.Text = VoiceService.Shared.HasFailed
                ? "Stopped unexpectedly. See the log file under System."
                : "Starting…";
            return;
        }

        VoiceStatusText.Text = status.State switch
        {
            "loading" => "Loading the voice…",
            "generating" or "speaking" => "Speaking.",
            "unavailable" or "failed" => $"Not working: {status.Detail ?? status.State}",
            _ => "On and ready."
        };
    }

    private static string SpeedLabel(double speed) => $"How fast it talks: {VoiceProtocol.ClampSpeed(speed):0.0}×";

    private void OnDownloadVoice(object sender, RoutedEventArgs e) =>
        RunDownload("The voice", VoiceService.Shared.DownloadAsync, VoiceProgress, () =>
        {
            // Downloaded to be heard, so it is switched on straight away.
            Settings.Current.VoiceEnabled = true;
            Settings.Current.Save();
            VoiceService.Shared.Restart();
        });

    private async void OnVoiceToggled(object sender, RoutedEventArgs e)
    {
        Settings.Current.VoiceEnabled = VoiceOnCheck.IsChecked == true;
        Settings.Current.Save();

        // Switching it on again is also the way out of a voice that kept
        // crashing, so it starts with a fresh restart allowance.
        if (Settings.Current.VoiceEnabled) VoiceService.Shared.Restart();
        else VoiceService.Shared.Apply();

        ShowVoice(true);
        if (!Settings.Current.VoiceEnabled) return;

        VoiceStatusText.Text = "Starting…";
        await Task.Delay(1500);
        await ShowVoiceStatusAsync();
    }

    private void OnVoiceChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || VoiceBox.SelectedIndex < 0) return;
        Settings.Current.VoiceName = VoiceProtocol.Voices[VoiceBox.SelectedIndex].Id;
        Settings.Current.Save();
        VoiceService.Shared.SendSettings();
    }

    private void OnVoiceSpeedChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (_loading) return;
        Settings.Current.VoiceSpeed = VoiceProtocol.ClampSpeed(e.NewValue);
        Settings.Current.Save();
        VoiceSpeedText.Text = SpeedLabel(Settings.Current.VoiceSpeed);
        VoiceService.Shared.SendSettings();
    }

    private void OnSpeakRepliesToggled(object sender, RoutedEventArgs e)
    {
        Settings.Current.SpeakReplies = SpeakRepliesCheck.IsChecked == true;
        Settings.Current.Save();
        VoiceService.Shared.SendSettings();
    }

    private async void OnClaudeClicked(object sender, RoutedEventArgs e)
    {
        var connected = ClaudeButton.Tag is true;
        ClaudeButton.IsEnabled = false;
        try
        {
            if (connected) await VoiceService.DisconnectClaudeAsync();
            else await VoiceService.ConnectClaudeAsync();
        }
        catch (Exception ex)
        {
            Log.Write($"Claude Code connection change failed: {ex}");
            MessageBox.Show(ex.Message, "VoiceOS", MessageBoxButton.OK, MessageBoxImage.Warning);
        }

        // What the settings file now says, not what was clicked.
        ShowClaude(await VoiceService.IsClaudeConnectedAsync());
        ClaudeButton.IsEnabled = true;
    }

    private void OnTestVoice(object sender, RoutedEventArgs e) => VoiceService.Shared.Speak(TestSentence);

    private void OnSpeakClipboard(object sender, RoutedEventArgs e)
    {
        var text = "";
        try
        {
            if (Clipboard.ContainsText()) text = Clipboard.GetText();
        }
        catch (Exception ex)
        {
            // Another app can hold the clipboard open for a moment.
            Log.Write($"Clipboard could not be read: {ex.Message}");
        }

        if (string.IsNullOrWhiteSpace(text))
        {
            TryCaption.Text = "The clipboard has no text. Copy an answer first.";
            return;
        }

        TryCaption.Text = TryHint;
        VoiceService.Shared.Speak(text);
    }

    private async void OnCheckUpdates(object sender, RoutedEventArgs e)
    {
        UpdateButton.IsEnabled = false;
        UpdateCaption.Text = "Checking…";
        try
        {
            var update = await Updater.CheckAsync();
            UpdateCaption.Text = update == null ? "You have the latest version." : $"Version {update.Version} is available.";
            if (update != null) await App.OfferUpdateAsync(update);
        }
        catch (Exception ex)
        {
            Log.Write($"Update check failed: {ex.Message}");
            UpdateCaption.Text = "Could not reach GitHub. Try again later.";
        }
        finally
        {
            UpdateButton.IsEnabled = true;
        }
    }

    // --- Handlers ---------------------------------------------------------

    private void OnLanguageChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || LanguageBox.SelectedIndex < 0) return;
        Settings.Current.Language = TrayIconController.Languages[LanguageBox.SelectedIndex].Code;
        Settings.Current.Save();
    }

    private void OnModelChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || ModelBox.SelectedIndex < 0) return;
        Settings.Current.Model = Models[ModelBox.SelectedIndex].File;
        Settings.Current.Save();
        UpdateRuntimeStatus();
    }

    private void OnOpenMicSettings(object sender, RoutedEventArgs e) =>
        Launch("ms-settings:privacy-microphone");

    private void OnOpenLog(object sender, RoutedEventArgs e)
    {
        if (!File.Exists(Log.FilePath)) File.WriteAllText(Log.FilePath, string.Empty);
        Launch(Log.FilePath);
    }

    private void OnOpenRuntimeFolder(object sender, RoutedEventArgs e)
    {
        var dir = WhisperServer.RuntimeDirectory;
        if (dir != null) Launch(dir);
    }

    private void OnStartupToggled(object sender, RoutedEventArgs e)
    {
        try
        {
            if (StartupCheck.IsChecked == true) StartupRegistration.Enable();
            else StartupRegistration.Disable();
        }
        catch (Exception ex)
        {
            Log.Write($"Could not update the startup entry: {ex}");
        }
        finally
        {
            // Show what the registry now says rather than what was clicked, so a
            // toggle that did not take is visible instead of silently assumed.
            StartupCheck.IsChecked = StartupRegistration.IsEnabled;
        }
    }

    private static void Launch(string target)
    {
        try
        {
            Process.Start(new ProcessStartInfo { FileName = target, UseShellExecute = true });
        }
        catch (Exception ex)
        {
            Log.Write($"Could not open {target}: {ex.Message}");
        }
    }
}
