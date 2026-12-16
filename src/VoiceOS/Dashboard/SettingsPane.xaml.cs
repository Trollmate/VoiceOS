using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using VoiceOS.Audio;
using VoiceOS.Data;
using VoiceOS.Input;
using VoiceOS.Setup;
using VoiceOS.Tray;
using VoiceOS.Whisper;

namespace VoiceOS.Dashboard;

public partial class SettingsPane : UserControl
{
    private static readonly ModelInfo[] Models = ModelCatalog.Models;

    private static readonly Lazy<HardwareInfo> Hardware = new(Downloads.DetectHardware);

    /// <summary>One download at a time, shared by every copy of this pane.</summary>
    private static Task? _download;

    private bool _loading;

    public SettingsPane()
    {
        InitializeComponent();
        Refresh();
    }

    public void Refresh()
    {
        _loading = true;

        HotkeyBox.ItemsSource = Enum.GetValues<HotkeyChoice>().Select(c => c.Label()).ToList();
        HotkeyBox.SelectedIndex = Array.IndexOf(Enum.GetValues<HotkeyChoice>(), Settings.Current.Hotkey);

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

        RuntimeStatus.Text = WhisperServer.Locate("whisper-server.exe") != null
            ? $"whisper-server.exe found in {runtimeDir}"
            : "whisper-server.exe missing. Reinstall VoiceOS.";
    }

    private void OnDownloadModel(object sender, RoutedEventArgs e)
    {
        if (ModelCatalog.Find(Settings.Current.Model) is { } model)
            RunDownload($"{model.Name}", (progress, ct) => Downloads.DownloadModelAsync(model, progress, ct));
    }

    private void OnDownloadGpuPack(object sender, RoutedEventArgs e) =>
        RunDownload("GPU acceleration", Downloads.DownloadGpuPackAsync);

    private async void RunDownload(string what, Func<IProgress<double>, CancellationToken, Task> work)
    {
        if (_download is { IsCompleted: false }) return;

        DownloadProgress.Value = 0;
        DownloadProgress.Visibility = Visibility.Visible;
        var progress = new Progress<double>(p => DownloadProgress.Value = p);
        _download = work(progress, CancellationToken.None);
        UpdateRuntimeStatus();

        try
        {
            await _download;
            // Whatever is running was started without this file.
            WhisperServer.Shared.Reload();
        }
        catch (Exception ex)
        {
            Log.Write($"{what} download failed: {ex}");
            MessageBox.Show($"{what} could not be downloaded:\n{ex.Message}\n\nCheck the connection and try again.",
                "VoiceOS", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally
        {
            DownloadProgress.Visibility = Visibility.Collapsed;
            Refresh();
        }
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

    private void OnHotkeyChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || HotkeyBox.SelectedIndex < 0) return;
        Settings.Current.Hotkey = Enum.GetValues<HotkeyChoice>()[HotkeyBox.SelectedIndex];
        Settings.Current.Save();
    }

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
