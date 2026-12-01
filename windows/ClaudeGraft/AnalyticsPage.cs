using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

public sealed class AnalyticsPage : Page
{
    private readonly ComboBox _period = new() { Header = L10n.Text("Period") };
    private readonly ComboBox _group = new() { Header = L10n.Text("Breakdown") };
    private readonly Button _refresh = new() { Content = L10n.Text("Refresh Analytics") };
    private readonly Grid _tiles = new() { ColumnSpacing = 10 };
    private readonly TextBlock _summary = new() { TextWrapping = TextWrapping.Wrap };
    private readonly ListView _rows = new() { SelectionMode = ListViewSelectionMode.None };
    private List<TokenAnalytics.Row> _entries = [];

    public AnalyticsPage()
    {
        var panel = new Grid { Padding = new Thickness(16), RowSpacing = 12 };
        for (var i = 0; i < 4; i++) panel.RowDefinitions.Add(new() { Height = i == 3 ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });
        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        _period.ItemsSource = new[] { L10n.Text("Today"), L10n.Text("7 Days"), L10n.Text("30 Days"), L10n.Text("All Time") };
        _group.ItemsSource = new[] { L10n.Text("By account"), L10n.Text("By model"), L10n.Text("By day") };
        _period.SelectedIndex = 1;
        _group.SelectedIndex = 0;
        AutomationProperties.SetAutomationId(_period, "analytics.period");
        AutomationProperties.SetAutomationId(_group, "analytics.breakdown");
        AutomationProperties.SetAutomationId(_refresh, "analytics.refresh");
        _refresh.VerticalAlignment = VerticalAlignment.Bottom;
        foreach (var item in new Control[] { _period, _group, _refresh }) bar.Children.Add(item);
        panel.Children.Add(bar);
        Grid.SetRow(_tiles, 1);
        panel.Children.Add(_tiles);
        Grid.SetRow(_summary, 2);
        panel.Children.Add(_summary);
        Grid.SetRow(_rows, 3);
        panel.Children.Add(_rows);
        Content = panel;
        _period.SelectionChanged += (_, _) => Draw();
        _group.SelectionChanged += (_, _) => Draw();
        _refresh.Click += async (_, _) => await Refresh();
        Loaded += async (_, _) => await Refresh();
    }

    private async Task Refresh()
    {
        if (!_refresh.IsEnabled) return;
        _refresh.IsEnabled = false;
        _summary.Text = L10n.Text("Reading Claude Code's transcripts…");
        try
        {
            var sessions = App.SharingResult?.Status?.Sessions ?? [];
            _entries = await Task.Run(() => TokenAnalytics.Read(sessions));
            Draw();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            _summary.Text = L10n.Text("The transcripts could not be read.");
        }
        finally { _refresh.IsEnabled = true; }
    }

    private void Draw()
    {
        var since = _period.SelectedIndex switch { 0 => DateTime.Today, 1 => DateTime.Today.AddDays(-6), 2 => DateTime.Today.AddDays(-29), _ => DateTime.MinValue };
        var rows = _entries.Where(r => r.Answer.At.LocalDateTime >= since).ToList();
        string Totals(IEnumerable<TokenAnalytics.Row> items)
        {
            var answers = items.Select(r => r.Answer).ToList();
            return L10n.Format("Input {0:N0} · Output {1:N0} · Cache writes {2:N0} · Cache reads {3:N0} · API equivalent US$ {4:N2}",
                answers.Sum(a => a.Input), answers.Sum(a => a.Output), answers.Sum(a => a.Write5m + a.Write1h),
                answers.Sum(a => a.Read), answers.Sum(a => a.ApiCost() ?? 0));
        }
        _tiles.Children.Clear();
        _tiles.ColumnDefinitions.Clear();
        void Tile(string title, string value, string id)
        {
            var index = _tiles.ColumnDefinitions.Count;
            _tiles.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var tile = new StackPanel();
            tile.Children.Add(new TextBlock { Text = title, TextWrapping = TextWrapping.Wrap, FontSize = 12 });
            tile.Children.Add(new TextBlock { Text = value, TextWrapping = TextWrapping.Wrap, FontSize = 18 });
            AutomationProperties.SetAutomationId(tile, "analytics." + id);
            Grid.SetColumn(tile, index);
            _tiles.Children.Add(tile);
        }
        var input = rows.Sum(r => r.Answer.Input);
        var writes = rows.Sum(r => r.Answer.Write5m + r.Answer.Write1h);
        var reads = rows.Sum(r => r.Answer.Read);
        Tile(L10n.Text("Input"), input.ToString("N0"), "input");
        Tile(L10n.Text("Output"), rows.Sum(r => r.Answer.Output).ToString("N0"), "output");
        Tile(L10n.Text("Cache writes"), writes.ToString("N0"), "cache-writes");
        Tile(L10n.Text("Cache reads"), reads.ToString("N0"), "cache-reads");
        Tile(L10n.Text("API equivalent"), $"US$ {rows.Sum(r => r.Answer.ApiCost() ?? 0):N2}", "cost");
        var notes = new List<string> { L10n.Format("Sessions: {0:N0}", rows.Select(r => r.Answer.Session).Distinct().Count()) };
        if (input + writes + reads > 0) notes.Add(L10n.Format("From the cache: {0:P0}", (double)reads / (input + writes + reads)));
        notes.Add(L10n.Format("Claude Code transcripts on this PC. API prices from November 2026. Tokens without a known price: {0:N0}.",
            rows.Where(r => r.Answer.ApiCost() == null).Sum(r => r.Answer.Total)));
        _summary.Text = string.Join(" · ", notes);
        var groups = rows.GroupBy(r => _group.SelectedIndex switch
        {
            1 => r.Answer.ModelKey,
            2 => r.Answer.At.LocalDateTime.ToString("yyyy-MM-dd") + " · " + r.Account,
            _ => r.Account
        });
        var sorted = _group.SelectedIndex == 2 ? groups.OrderBy(g => g.Key) : groups.OrderByDescending(g => g.Sum(r => r.Answer.ApiCost() ?? 0));
        _rows.Items.Clear();
        if (rows.Count == 0)
        {
            _rows.Items.Add(new TextBlock { Text = L10n.Text("No Claude Code use in this period.") });
            return;
        }
        if (_group.SelectedIndex == 2)
        {
            _rows.Items.Add(DailyCostChart.Create(rows));
            return;
        }
        foreach (var group in sorted)
            _rows.Items.Add(new TextBlock { Text = group.Key + "\n" + Totals(group), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(4) });
    }
}
