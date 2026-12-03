using ClaudeGraft.Core;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace ClaudeGraft;

public sealed partial class AnalyticsPage : Page
{
    private List<TokenAnalytics.Row> _rows = [];
    private bool _read;
    private bool _reading;
    private readonly TextBlock[] _values = new TextBlock[5];
    private readonly Border[] _tiles = new Border[5];

    public AnalyticsPage()
    {
        InitializeComponent();
        NavigationCacheMode = Microsoft.UI.Xaml.Navigation.NavigationCacheMode.Required;
        NoteText.Text = TokenText.Explanation;
        BuildTiles();
        Loaded += async (_, _) => await Refresh();
    }

    private void Period_Changed(object sender, SelectionChangedEventArgs e) => Draw();
    private void Breakdown_Changed(object sender, SelectionChangedEventArgs e) => Draw();
    private async void Refresh_Click(object sender, RoutedEventArgs e) => await Refresh();

    private void BuildTiles()
    {
        Tile(0, L10n.Text("Input"), "input");
        Tile(1, L10n.Text("Output"), "output");
        Tile(2, L10n.Text("Cache writes"), "cache-writes");
        Tile(3, L10n.Text("Cache reads"), "cache-reads");
        Tile(4, L10n.Text("API equivalent"), "cost", strong: true);
    }

    private void Tile(int place, string title, string id, bool strong = false)
    {
        Tiles.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var caption = new TextBlock { Text = title, FontSize = 12, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis,
            Foreground = Themed.Brush("TextFillColorSecondaryBrush") };
        var value = new TextBlock { FontSize = 18, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis,
            FontWeight = strong ? FontWeights.SemiBold : FontWeights.Normal };
        Typography.SetNumeralAlignment(value, FontNumeralAlignment.Tabular);
        foreach (var text in new[] { caption, value }) AutomationProperties.SetAccessibilityView(text, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        var inside = new StackPanel { Spacing = 2, Padding = new Thickness(10, 8, 10, 8), Children = { caption, value } };
        // The fill is a layer of its own, since a brush's opacity would be shared by every user of the theme brush.
        var fill = new Border { Background = Themed.Brush("TextFillColorSecondaryBrush"), Opacity = 0.08, CornerRadius = new CornerRadius(8) };
        var tile = new Border { CornerRadius = new CornerRadius(8), Child = new Grid { Children = { fill, inside } } };
        AutomationProperties.SetName(tile, title);
        AutomationProperties.SetAutomationId(tile, "analytics." + id);
        Grid.SetColumn(tile, place);
        Tiles.Children.Add(tile);
        _values[place] = value;
        _tiles[place] = tile;
    }

    private void Busy(bool busy)
    {
        _reading = busy;
        RefreshButton.IsEnabled = !busy;
        RefreshIcon.Visibility = busy ? Visibility.Collapsed : Visibility.Visible;
        RefreshRing.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        RefreshRing.IsActive = busy;
    }

    private async Task Refresh()
    {
        if (_reading) return;
        Busy(true);
        if (!_read) ShowReading(L10n.Text("Reading Claude Code's transcripts…"), true);
        try
        {
            var sessions = App.SharingResult?.Status?.Sessions ?? [];
            _rows = await Task.Run(() => TokenAnalytics.Read(sessions));
            _read = true;
            Draw();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            if (_read) Summary.Text = L10n.Text("The transcripts could not be read.");
            else ShowReading(L10n.Text("The transcripts could not be read."), false);
        }
        finally { Busy(false); }
    }

    private void ShowReading(string text, bool working)
    {
        ReadingText.Text = text;
        ReadingRing.IsActive = working;
        ReadingRing.Visibility = working ? Visibility.Visible : Visibility.Collapsed;
        Reading.Visibility = Visibility.Visible;
        Figures.Visibility = Visibility.Collapsed;
    }

    private TokenAccountNames Names()
    {
        var keys = TokenAnalytics.AccountKeys();
        // Answers are counted under an account's key, which names its organization where an address has several.
        var saved = PoolAccounts.Load();
        var accounts = saved.Select(a => a with { AccountUuid = keys.GetValueOrDefault(a.Id, a.Id) }).ToList();
        var claudes = new List<TokenAccountNames.Claude> { new(UsageSharing.MainKey, "Claude", keys.GetValueOrDefault(UsageSharing.MainKey)) };
        claudes.AddRange(App.Store.Shortcuts.Select(s => new TokenAccountNames.Claude(s.Id.ToString(), s.Name, keys.GetValueOrDefault(s.Id.ToString()))));
        return new TokenAccountNames(claudes, accounts, key => MainPage.PresetOf(key, saved));
    }

    private void Draw()
    {
        if (!_read) return;
        Reading.Visibility = Visibility.Collapsed;
        Figures.Visibility = Visibility.Visible;
        var zone = TimeZoneInfo.Local;
        var period = (TokenPeriod)Math.Max(0, Period.SelectedIndex);
        var report = TokenReport.Make(_rows, TokenReport.Start(period, DateTimeOffset.Now, zone), zone);
        var total = report.Total;
        string[] figures = [TokenText.Tokens(total.Input), TokenText.Tokens(total.Output), TokenText.Tokens(total.CacheWrite),
            TokenText.Tokens(total.CacheRead), TokenText.Dollars(total.Cost)];
        for (var i = 0; i < figures.Length; i++)
        {
            _values[i].Text = figures[i];
            AutomationProperties.SetHelpText(_tiles[i], figures[i]);
        }
        Summary.Text = TokenText.Summary(report);
        ToolTipService.SetToolTip(Summary, Summary.Text);

        Body.Children.Clear();
        if (total.Answers == 0)
        {
            Body.Children.Add(new TextBlock
            {
                Text = L10n.Text("No Claude Code use in this period."),
                Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
                TextAlignment = TextAlignment.Center,
            });
            AutomationProperties.SetAutomationId(Body.Children[0], "analytics.empty");
            return;
        }
        var names = Names();
        switch (Breakdown.SelectedIndex)
        {
            case 1:
                Body.Children.Add(List(report.Models.Select((m, place) =>
                    Row(m.Model, null, null, m.Totals, "analytics.model." + place))));
                break;
            case 2:
                Body.Children.Add(DailyCostChart.Create(report, names));
                break;
            default:
                Body.Children.Add(List(report.Accounts.Select((a, place) =>
                    Row(names.Name(a.Account), names.Detail(a.Account),
                        names.Preset(a.Account) is { } preset ? IconPreset.Accent(preset) : null, a.Totals, "analytics.account." + place))));
                break;
        }
    }

    private UIElement List(IEnumerable<UIElement> rows)
    {
        var stack = new StackPanel();
        var place = 0;
        foreach (var row in rows)
        {
            var holder = new Grid { Padding = new Thickness(0, 8, 0, 8) };
            if (place++ > 0)
            {
                holder.BorderThickness = new Thickness(0, 1, 0, 0);
                holder.BorderBrush = Themed.Brush("DividerStrokeColorDefaultBrush");
            }
            holder.Children.Add(row);
            stack.Children.Add(holder);
        }
        // Scrolls down only: its width is the page's, so the scroller's width pitfall never applies.
        var scroller = new ScrollViewer { Content = stack, HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        return new Border { Style = (Style)Resources["Card"], Padding = new Thickness(16, 0, 16, 0), Child = scroller };
    }

    private static UIElement Row(string name, string? detail, Rgb? colour, TokenTotals totals, string id)
    {
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto, MinWidth = 70 });

        var dot = colour is { } c
            ? new Ellipse { Fill = new SolidColorBrush(Windows.UI.Color.FromArgb(255, c.R, c.G, c.B)) }
            : new Ellipse { Fill = Themed.Brush("TextFillColorSecondaryBrush"), Opacity = 0.4 };
        dot.Width = dot.Height = 8;
        dot.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(dot);

        var label = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        label.Children.Add(new TextBlock { Text = name, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
        if (detail is not null)
            label.Children.Add(new TextBlock { Text = detail, FontSize = 12, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis,
                Foreground = Themed.Brush("TextFillColorSecondaryBrush") });
        Grid.SetColumn(label, 1);
        row.Children.Add(label);

        var counts = new TextBlock
        {
            Text = L10n.Format("{0} in · {1} out · {2} cache", TokenText.Tokens(totals.Input), TokenText.Tokens(totals.Output),
                TokenText.Tokens(totals.CacheWrite + totals.CacheRead)),
            FontSize = 12, MaxLines = 1, VerticalAlignment = VerticalAlignment.Center,
            Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
        };
        Typography.SetNumeralAlignment(counts, FontNumeralAlignment.Tabular);
        Grid.SetColumn(counts, 2);
        row.Children.Add(counts);

        var cost = new TextBlock { Text = TokenText.Dollars(totals.Cost), TextAlignment = TextAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        Typography.SetNumeralAlignment(cost, FontNumeralAlignment.Tabular);
        Grid.SetColumn(cost, 3);
        row.Children.Add(cost);

        foreach (var child in row.Children)
            AutomationProperties.SetAccessibilityView(child, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        AutomationProperties.SetName(row, name);
        AutomationProperties.SetHelpText(row, L10n.Format("{0} tokens, {1} at API prices", TokenText.Tokens(totals.Total), TokenText.Dollars(totals.Cost)));
        AutomationProperties.SetAutomationId(row, id);
        return row;
    }
}
