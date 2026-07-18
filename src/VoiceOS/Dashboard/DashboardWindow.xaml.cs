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
        ShowPane(0);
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
