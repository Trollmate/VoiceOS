using System.Windows;
using System.Windows.Controls;
using VoiceOS.Data;
using VoiceOS.Input;

namespace VoiceOS.Dashboard;

public partial class OverviewPane : UserControl
{
    /// <summary>Row shape for the app-usage bar list.</summary>
    private sealed record UsageRow(string App, int Count, double BarWidth);

    private const double UsageBarMaxWidth = 110;

    public OverviewPane()
    {
        InitializeComponent();
        Refresh();
        HistoryStore.Shared.Changed += Refresh;
    }

    public void Refresh()
    {
        if (!Dispatcher.CheckAccess())
        {
            Dispatcher.Invoke(Refresh);
            return;
        }

        var store = HistoryStore.Shared;

        DictationsValue.Text = store.TotalDictations.ToString("N0");
        WordsValue.Text = store.TotalWords.ToString("N0");
        TimeSavedValue.Text = HistoryStore.FormatDuration(store.TimeSavedSeconds);

        var usage = store.AppUsage;
        var hasData = usage.Count > 0;

        AppUsageSection.Visibility = hasData ? Visibility.Visible : Visibility.Collapsed;
        EmptyState.Visibility = hasData ? Visibility.Collapsed : Visibility.Visible;

        if (!hasData)
        {
            EmptyHint.Text = GlobalShortcut.Shared.Problem ?? GlobalShortcut.Shared.Current.Gesture;
            return;
        }

        var max = Math.Max(1, usage[0].Count);
        AppUsageList.ItemsSource = usage
            .Take(6)
            .Select(u => new UsageRow(u.App, u.Count, UsageBarMaxWidth * u.Count / max))
            .ToList();
    }
}
