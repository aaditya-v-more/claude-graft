using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

public sealed partial class AnalyticsPage : Page
{
    private List<TokenAnalytics.Row> _entries = [];

    public AnalyticsPage()
    {
        InitializeComponent();
        NavigationCacheMode = Microsoft.UI.Xaml.Navigation.NavigationCacheMode.Required;
        Period.SelectedIndex = 1;
        Breakdown.SelectedIndex = 0;
        Period.SelectionChanged += (_, _) => Draw();
        Breakdown.SelectionChanged += (_, _) => Draw();
        Loaded += async (_, _) => await Refresh();
    }

    private async void Refresh_Click(object sender, RoutedEventArgs e) => await Refresh();

    private async Task Refresh()
    {
        if (!RefreshButton.IsEnabled) return;
        RefreshButton.IsEnabled = false;
        Summary.Text = L10n.Text("Reading Claude Code's transcripts…");
        try
        {
            var sessions = App.SharingResult?.Status?.Sessions ?? [];
            _entries = await Task.Run(() => TokenAnalytics.Read(sessions));
            Draw();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Summary.Text = L10n.Text("The transcripts could not be read.");
        }
        finally { RefreshButton.IsEnabled = true; }
    }

    private void Draw()
    {
        var since = Period.SelectedIndex switch { 0 => DateTime.Today, 1 => DateTime.Today.AddDays(-6), 2 => DateTime.Today.AddDays(-29), _ => DateTime.MinValue };
        var rows = _entries.Where(r => r.Answer.At.LocalDateTime >= since).ToList();
        string Totals(IEnumerable<TokenAnalytics.Row> items)
        {
            var answers = items.Select(r => r.Answer).ToList();
            return L10n.Format("Input {0:N0} · Output {1:N0} · Cache writes {2:N0} · Cache reads {3:N0} · API equivalent US$ {4:N2}",
                answers.Sum(a => a.Input), answers.Sum(a => a.Output), answers.Sum(a => a.Write5m + a.Write1h),
                answers.Sum(a => a.Read), answers.Sum(a => a.ApiCost() ?? 0));
        }
        Tiles.Children.Clear();
        Tiles.ColumnDefinitions.Clear();
        void Tile(string title, string value, string id)
        {
            var index = Tiles.ColumnDefinitions.Count;
            Tiles.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var tile = new StackPanel();
            tile.Children.Add(new TextBlock { Text = title, TextWrapping = TextWrapping.Wrap, FontSize = 12 });
            tile.Children.Add(new TextBlock { Text = value, TextWrapping = TextWrapping.Wrap, FontSize = 18 });
            AutomationProperties.SetAutomationId(tile, "analytics." + id);
            Grid.SetColumn(tile, index);
            Tiles.Children.Add(tile);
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
        Summary.Text = string.Join(" · ", notes);
        var groups = rows.GroupBy(r => Breakdown.SelectedIndex switch
        {
            1 => r.Answer.ModelKey,
            2 => r.Answer.At.LocalDateTime.ToString("yyyy-MM-dd") + " · " + r.Account,
            _ => r.Account
        });
        var sorted = Breakdown.SelectedIndex == 2 ? groups.OrderBy(g => g.Key) : groups.OrderByDescending(g => g.Sum(r => r.Answer.ApiCost() ?? 0));
        Entries.Items.Clear();
        if (rows.Count == 0)
        {
            Entries.Items.Add(new TextBlock { Text = L10n.Text("No Claude Code use in this period.") });
            return;
        }
        if (Breakdown.SelectedIndex == 2)
        {
            Entries.Items.Add(DailyCostChart.Create(rows));
            return;
        }
        foreach (var group in sorted)
            Entries.Items.Add(new TextBlock { Text = group.Key + "\n" + Totals(group), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(4) });
    }
}
