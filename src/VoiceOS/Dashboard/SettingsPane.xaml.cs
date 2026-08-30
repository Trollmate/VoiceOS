using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using VoiceOS.Audio;
using VoiceOS.Data;
using VoiceOS.Input;
using VoiceOS.Tray;
using VoiceOS.Whisper;

namespace VoiceOS.Dashboard;

public partial class SettingsPane : UserControl
{
    /// <summary>Models the setup script knows how to fetch.</summary>
    private static readonly (string Label, string File)[] Models =
    [
        ("Large v3 Turbo (1.6 GB)", "ggml-large-v3-turbo.bin"),
        ("Medium (1.5 GB)", "ggml-medium.bin"),
        ("Small (488 MB)", "ggml-small.bin"),
        ("Base (142 MB)", "ggml-base.bin")
    ];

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

        ModelBox.ItemsSource = Models.Select(m => m.Label).ToList();
        var modelIndex = Array.FindIndex(Models, m => m.File == Settings.Current.Model);
        ModelBox.SelectedIndex = modelIndex >= 0 ? modelIndex : 0;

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
        var runtimeDir = WhisperServer.RuntimeDirectory;
        var modelPresent = WhisperServer.Locate(Settings.Current.Model) != null;
        var serverPresent = WhisperServer.Locate("whisper-server.exe") != null;

        ModelCaption.Text = modelPresent
            ? "Installed and ready."
            : "Not downloaded — run tools\\setup.ps1 to fetch it.";

        RuntimeStatus.Text = serverPresent
            ? $"whisper-server.exe found in {runtimeDir}"
            : "whisper-server.exe missing — run tools\\setup.ps1.";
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
