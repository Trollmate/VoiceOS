using System.Drawing;
using System.IO;
using System.Windows.Forms;
using VoiceOS.Data;
using VoiceOS.Input;

namespace VoiceOS.Tray;

/// <summary>
/// Tray icon and its menu. Windows counterpart of the macOS NSStatusItem.
/// </summary>
public sealed class TrayIconController : IDisposable
{
    private readonly NotifyIcon _icon;
    private readonly ToolStripMenuItem _hint;

    public event Action? DashboardRequested;
    public event Action? QuitRequested;

    public static readonly (string Title, string Code)[] Languages =
    [
        ("Auto-detect", "auto"), ("English", "en"), ("Deutsch", "de"),
        ("Español", "es"), ("Français", "fr"), ("Italiano", "it"),
        ("Português", "pt"), ("Nederlands", "nl")
    ];

    public TrayIconController()
    {
        _hint = new ToolStripMenuItem($"Hold {Settings.Current.Hotkey.Label()} to dictate")
        {
            Enabled = false
        };

        var menu = new ContextMenuStrip();
        menu.Items.Add(_hint);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(BuildHotkeyMenu());
        menu.Items.Add(BuildLanguageMenu());
        menu.Items.Add(new ToolStripSeparator());

        var dashboard = new ToolStripMenuItem("Open Dashboard…");
        dashboard.Click += (_, _) => DashboardRequested?.Invoke();
        menu.Items.Add(dashboard);

        var mic = new ToolStripMenuItem("Microphone Privacy Settings…");
        mic.Click += (_, _) => OpenMicrophoneSettings();
        menu.Items.Add(mic);

        menu.Items.Add(new ToolStripSeparator());

        var quit = new ToolStripMenuItem("Quit VoiceOS");
        quit.Click += (_, _) => QuitRequested?.Invoke();
        menu.Items.Add(quit);

        menu.Opening += (_, _) => RefreshMenu(menu);

        _icon = new NotifyIcon
        {
            Icon = LoadIcon(),
            Text = "VoiceOS",
            Visible = true,
            ContextMenuStrip = menu
        };

        _icon.DoubleClick += (_, _) => DashboardRequested?.Invoke();
    }

    private ToolStripMenuItem BuildHotkeyMenu()
    {
        var parent = new ToolStripMenuItem("Push-to-talk Key") { Name = "hotkey" };

        foreach (var choice in Enum.GetValues<HotkeyChoice>())
        {
            var captured = choice;
            var item = new ToolStripMenuItem(choice.Label())
            {
                Tag = choice,
                Checked = Settings.Current.Hotkey == choice
            };
            item.Click += (_, _) =>
            {
                Settings.Current.Hotkey = captured;
                Settings.Current.Save();
            };
            parent.DropDownItems.Add(item);
        }

        return parent;
    }

    private ToolStripMenuItem BuildLanguageMenu()
    {
        var parent = new ToolStripMenuItem("Language") { Name = "language" };

        foreach (var (title, code) in Languages)
        {
            var captured = code;
            var item = new ToolStripMenuItem(title)
            {
                Tag = code,
                Checked = Settings.Current.Language == code
            };
            item.Click += (_, _) =>
            {
                Settings.Current.Language = captured;
                Settings.Current.Save();
            };
            parent.DropDownItems.Add(item);
        }

        return parent;
    }

    /// <summary>
    /// Re-sync the hint and check marks when the menu opens, so changes made in
    /// the dashboard show up here too.
    /// </summary>
    private void RefreshMenu(ContextMenuStrip menu)
    {
        _hint.Text = $"Hold {Settings.Current.Hotkey.Label()} to dictate";

        foreach (var item in menu.Items.OfType<ToolStripMenuItem>())
        {
            switch (item.Name)
            {
                case "hotkey":
                    foreach (var sub in item.DropDownItems.OfType<ToolStripMenuItem>())
                        sub.Checked = (HotkeyChoice?)sub.Tag == Settings.Current.Hotkey;
                    break;
                case "language":
                    foreach (var sub in item.DropDownItems.OfType<ToolStripMenuItem>())
                        sub.Checked = (string?)sub.Tag == Settings.Current.Language;
                    break;
            }
        }
    }

    public void ShowBalloon(string title, string message)
    {
        _icon.BalloonTipTitle = title;
        _icon.BalloonTipText = message;
        _icon.ShowBalloonTip(5000);
    }

    private static void OpenMicrophoneSettings()
    {
        try
        {
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo
            {
                FileName = "ms-settings:privacy-microphone",
                UseShellExecute = true
            });
        }
        catch (Exception ex)
        {
            Log.Write($"Could not open microphone settings: {ex.Message}");
        }
    }

    private static Icon LoadIcon()
    {
        var path = Path.Combine(AppContext.BaseDirectory, "Assets", "tray.ico");
        if (File.Exists(path))
        {
            try { return new Icon(path); }
            catch (Exception ex) { Log.Write($"tray.ico unreadable: {ex.Message}"); }
        }
        return SystemIcons.Application;
    }

    public void Dispose()
    {
        _icon.Visible = false;
        _icon.Dispose();
    }
}
