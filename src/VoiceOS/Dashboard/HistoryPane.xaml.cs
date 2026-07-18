using System.Windows;
using System.Windows.Controls;
using VoiceOS.Data;

namespace VoiceOS.Dashboard;

public partial class HistoryPane : UserControl
{
    public HistoryPane()
    {
        InitializeComponent();
        Refresh();
        HistoryStore.Shared.Changed += Refresh;
    }

    private void Refresh()
    {
        if (!Dispatcher.CheckAccess())
        {
            Dispatcher.Invoke(Refresh);
            return;
        }

        var query = SearchBox.Text?.Trim() ?? string.Empty;

        var entries = HistoryStore.Shared.Entries.AsEnumerable();
        if (query.Length > 0)
        {
            entries = entries.Where(e =>
                e.Text.Contains(query, StringComparison.CurrentCultureIgnoreCase));
        }

        var list = entries.ToList();
        EntryList.ItemsSource = list;

        var anyHistory = HistoryStore.Shared.Entries.Count > 0;
        EmptyState.Visibility = anyHistory ? Visibility.Collapsed : Visibility.Visible;
        Scroller.Visibility = anyHistory ? Visibility.Visible : Visibility.Collapsed;
        ClearButton.Visibility = anyHistory ? Visibility.Visible : Visibility.Collapsed;
        SearchBox.Visibility = anyHistory ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OnSearchChanged(object sender, TextChangedEventArgs e) => Refresh();

    private void OnClear(object sender, RoutedEventArgs e)
    {
        var confirm = MessageBox.Show(
            "Delete all dictation history? This cannot be undone.",
            "Clear history", MessageBoxButton.OKCancel, MessageBoxImage.Warning);

        if (confirm == MessageBoxResult.OK) HistoryStore.Shared.Clear();
    }

    private void OnCopyEntry(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: DictationEntry entry }) return;

        try
        {
            Clipboard.SetText(entry.Text);
        }
        catch (Exception ex)
        {
            Log.Write($"Copy from history failed: {ex.Message}");
        }
    }

    private void OnDeleteEntry(object sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: DictationEntry entry }) HistoryStore.Shared.Delete(entry);
    }
}
