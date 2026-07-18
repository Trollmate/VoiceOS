using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using VoiceOS.Data;
using VoiceOS.Input;
using VoiceOS.Tray;
using VoiceOS.Whisper;

namespace VoiceOS.Dashboard;

public partial class SettingsPane : UserControl
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValueName = "VoiceOS";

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

        LanguageBox.ItemsSource = TrayIconController.Languages.Select(l => l.Title).ToList();
        LanguageBox.SelectedIndex = Math.Max(0,
            Array.FindIndex(TrayIconController.Languages, l => l.Code == Settings.Current.Language));

        ModelBox.ItemsSource = Models.Select(m => m.Label).ToList();
        var modelIndex = Array.FindIndex(Models, m => m.File == Settings.Current.Model);
        ModelBox.SelectedIndex = modelIndex >= 0 ? modelIndex : 0;

        StartupCheck.IsChecked = IsStartupEnabled();

        UpdateRuntimeStatus();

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
        var enable = StartupCheck.IsChecked == true;

        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey, writable: true);
            if (key == null) return;

            if (enable)
            {
                var exe = Environment.ProcessPath;
                if (exe != null) key.SetValue(RunValueName, $"\"{exe}\"");
            }
            else
            {
                key.DeleteValue(RunValueName, throwOnMissingValue: false);
            }
        }
        catch (Exception ex)
        {
            Log.Write($"Could not update startup entry: {ex.Message}");
            StartupCheck.IsChecked = IsStartupEnabled();
        }
    }

    private static bool IsStartupEnabled()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey);
            return key?.GetValue(RunValueName) != null;
        }
        catch
        {
            return false;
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
