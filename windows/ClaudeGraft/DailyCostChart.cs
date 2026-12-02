using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace ClaudeGraft;

/// <summary>Stacked bars of API cost by day and account, drawn to fill the room it is given.</summary>
internal static class DailyCostChart
{
    private const double Gap = 8;
    private const double LabelSize = 12;

    public static FrameworkElement Create(TokenReport report, TokenAccountNames names)
    {
        var legend = new List<(string Name, Brush Brush)>();
        Brush BrushOf(TokenAccount account)
        {
            var name = names.Name(account);
            if (legend.FirstOrDefault(l => l.Name == name).Brush is { } known) return known;
            Brush brush = names.Preset(account) is { } preset && IconPreset.Accent(preset) is var c
                ? new SolidColorBrush(Windows.UI.Color.FromArgb(255, c.R, c.G, c.B))
                : Themed.Brush("TextFillColorSecondaryBrush");
            legend.Add((name, brush));
            return brush;
        }
        // One entry a name: two keys that turned out to be one account would otherwise be listed twice.
        foreach (var line in report.Accounts) BrushOf(line.Account);

        var root = new Grid { RowSpacing = Gap };
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        AutomationProperties.SetName(root, L10n.Text("API equivalent by day"));
        AutomationProperties.SetAutomationId(root, "analytics.days");

        var plot = new Canvas { MinHeight = 80 };
        var key = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Left };
        Grid.SetRow(key, 1);
        root.Children.Add(plot);
        root.Children.Add(key);

        double keyedAt = -1;
        root.SizeChanged += (_, e) =>
        {
            if (e.NewSize.Width != keyedAt) { keyedAt = e.NewSize.Width; Key(key, legend, e.NewSize.Width); }
        };
        plot.SizeChanged += (_, e) => Draw(plot, e.NewSize, report, names, BrushOf);
        return root;
    }

    private static TextBlock Label(string text, bool right = false) => new()
    {
        Text = text,
        FontSize = LabelSize,
        Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
        TextWrapping = TextWrapping.NoWrap,
        TextAlignment = right ? TextAlignment.Right : TextAlignment.Center,
        IsHitTestVisible = false,
    };

    private static Windows.Foundation.Size Measured(UIElement element)
    {
        element.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        return element.DesiredSize;
    }

    // Wrapped by hand: WinUI has no wrapping panel, and the legend runs to as many lines as the width needs.
    private static void Key(StackPanel key, List<(string Name, Brush Brush)> legend, double width)
    {
        key.Children.Clear();
        StackPanel? line = null;
        var used = 0.0;
        foreach (var (name, brush) in legend)
        {
            var item = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            item.Children.Add(new Border { Width = 10, Height = 10, CornerRadius = new CornerRadius(2), Background = brush, VerticalAlignment = VerticalAlignment.Center });
            item.Children.Add(Label(name));
            var size = Measured(item).Width + 14;
            if (line is null || used + size > width && line.Children.Count > 0)
            {
                line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
                key.Children.Add(line);
                used = 0;
            }
            line.Children.Add(item);
            used += size;
        }
    }

    private static double Step(double most)
    {
        var raw = most / 4;
        var scale = Math.Pow(10, Math.Floor(Math.Log10(raw)));
        var mantissa = raw / scale;
        return scale * (mantissa <= 1 ? 1 : mantissa <= 2 ? 2 : mantissa <= 5 ? 5 : 10);
    }

    private static void Draw(Canvas plot, Windows.Foundation.Size size, TokenReport report, TokenAccountNames names, Func<TokenAccount, Brush> brushOf)
    {
        plot.Children.Clear();
        if (report.Days.Count == 0 || size.Width < 1 || size.Height < 1) return;
        var days = report.Days.GroupBy(d => d.Day).OrderBy(g => g.Key).ToList();
        var first = days[0].Key.DayNumber;
        var span = days[^1].Key.DayNumber - first + 1;
        var most = (double)days.Max(g => g.Sum(d => d.Totals.Cost));
        var step = Step(most > 0 ? most : 1);
        var top = step * Math.Ceiling((most > 0 ? most : 1) / step);

        var ticks = Enumerable.Range(0, (int)Math.Round(top / step) + 1).Select(i => i * step).ToList();
        var tickLabels = ticks.Select(t => Label(TokenText.Dollars((decimal)t), right: true)).ToList();
        var axisWidth = tickLabels.Max(l => Measured(l).Width);
        var labelHeight = Measured(tickLabels[0]).Height;
        var left = axisWidth + 8;
        var width = size.Width - left;
        var height = size.Height - labelHeight - 6;
        if (width < 20 || height < 20) return;

        var rule = Themed.Brush("DividerStrokeColorDefaultBrush");
        for (var i = 0; i < ticks.Count; i++)
        {
            var y = height - ticks[i] / top * height;
            var line = new Rectangle { Width = width, Height = 1, Fill = rule, IsHitTestVisible = false };
            Canvas.SetLeft(line, left);
            Canvas.SetTop(line, Math.Min(y, height - 1));
            plot.Children.Add(line);
            var label = tickLabels[i];
            label.Width = axisWidth;
            Canvas.SetTop(label, Math.Clamp(y - labelHeight / 2, 0, height - labelHeight / 2));
            plot.Children.Add(label);
        }

        var slot = width / span;
        var bar = Math.Clamp(slot * 0.7, 1, 64);
        var every = 1;
        var sample = Measured(Label(TokenText.Day(days[0].Key))).Width + 10;
        while (slot * every < sample) every++;
        foreach (var day in days)
        {
            var centre = left + (day.Key.DayNumber - first + 0.5) * slot;
            var floor = height;
            foreach (var part in day)
            {
                var segment = (double)part.Totals.Cost / top * height;
                var description = $"{day.Key:d} · {names.Name(part.Account)} · {TokenText.Dollars(part.Totals.Cost)}";
                var rect = new Rectangle { Width = bar, Height = Math.Max(0, segment), Fill = brushOf(part.Account) };
                AutomationProperties.SetName(rect, description);
                ToolTipService.SetToolTip(rect, description);
                Canvas.SetLeft(rect, centre - bar / 2);
                Canvas.SetTop(rect, floor - rect.Height);
                plot.Children.Add(rect);
                floor -= segment;
            }
            if ((day.Key.DayNumber - first) % every != 0) continue;
            var date = Label(TokenText.Day(day.Key));
            var wide = Measured(date).Width;
            date.Width = wide;
            Canvas.SetLeft(date, Math.Clamp(centre - wide / 2, left, Math.Max(left, size.Width - wide)));
            Canvas.SetTop(date, height + 6);
            plot.Children.Add(date);
        }
    }
}
