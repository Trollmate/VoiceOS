using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using VoiceOS.Interop;

namespace VoiceOS.Dashboard;

public partial class DashboardWindow : Window
{
    private readonly OverviewPane _overview = new();
    private readonly HistoryPane _history = new();
    private readonly TranscribePane _transcribe = new();
    private readonly SettingsPane _settings = new();

    public DashboardWindow()
    {
        InitializeComponent();

        // Selecting the first tab has to wait until the window is built. Setting
        // SelectedIndex in the XAML instead raised SelectionChanged as the nav
        // list itself finished loading, which ran ShowPane before the Detail
        // pane further down the file existed - so opening the dashboard threw.
        Nav.SelectedIndex = 0;

        SourceInitialized += OnSourceInitialized;
    }

    /// <summary>
    /// The title bar and frame belong to the window manager, not WPF, so they
    /// have to be darkened through DWM once the handle exists. The colours come
    /// from the app palette so the frame matches the window it wraps.
    /// </summary>
    private void OnSourceInitialized(object? sender, EventArgs e)
    {
        var caption = ((SolidColorBrush)FindResource("WindowBackground")).Color;
        var border = ((SolidColorBrush)FindResource("WindowBorder")).Color;

        DarkChrome.Apply(new WindowInteropHelper(this).Handle, caption, border);
    }

    public void ShowSettings() => Nav.SelectedIndex = 3;

    private void OnNavChanged(object sender, SelectionChangedEventArgs e) => ShowPane(Nav.SelectedIndex);

    private void ShowPane(int index)
    {
        switch (index)
        {
            case 0:
                _overview.Refresh();
                Detail.Content = _overview;
                break;
            case 1:
                Detail.Content = _history;
                break;
            case 2:
                Detail.Content = _transcribe;
                break;
            case 3:
                _settings.Refresh();
                Detail.Content = _settings;
                break;
        }
    }
}
