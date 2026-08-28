using System.Windows;
using System.Windows.Controls;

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
    }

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
