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
        // A layer of its own, so a plot too small to draw can be hidden without a child-by-child pass.
        var layer = new Canvas();
        plot.Children.Add(layer);
        var key = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Left };
        Grid.SetRow(key, 1);
        root.Children.Add(plot);
        root.Children.Add(key);

        var wrapKey = Legend(key, legend);
        var scene = report.Days.Count == 0 ? null : Scene(layer, report, names, BrushOf);

        // The pane animates its width, so this resizes every frame: everything is built above, and a frame only places it.
        var frame = new Frame(() =>
        {
            wrapKey(root.ActualWidth);
            scene?.Place(new Windows.Foundation.Size(plot.ActualWidth, plot.ActualHeight));
        });
        root.SizeChanged += (_, _) => frame.Queue();
        plot.SizeChanged += (_, _) => frame.Queue();
        return root;
    }

    private sealed class Frame(Action run)
    {
        private bool _queued;

        public void Queue()
        {
            if (_queued) return;
            _queued = true;
            CompositionTarget.Rendering += OnRendering;
        }

        private void OnRendering(object? sender, object e)
        {
            CompositionTarget.Rendering -= OnRendering;
            _queued = false;
            run();
        }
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
    private static Action<double> Legend(StackPanel key, List<(string Name, Brush Brush)> legend)
    {
        var items = legend.Select(l =>
        {
            var item = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            item.Children.Add(new Border { Width = 10, Height = 10, CornerRadius = new CornerRadius(2), Background = l.Brush, VerticalAlignment = VerticalAlignment.Center });
            item.Children.Add(Label(l.Name));
            return (Item: item, Size: Measured(item).Width + 14);
        }).ToList();
        var shape = new List<int>();
        var lines = new List<StackPanel>();
        return width =>
        {
            var counts = new List<int>();
            var used = 0.0;
            foreach (var (_, size) in items)
            {
                if (counts.Count == 0 || used + size > width) { counts.Add(0); used = 0; }
                counts[^1]++;
                used += size;
            }
            if (counts.SequenceEqual(shape)) return;
            shape = counts;
            foreach (var old in lines) old.Children.Clear();
            key.Children.Clear();
            lines.Clear();
            var at = 0;
            foreach (var count in counts)
            {
                var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
                foreach (var (item, _) in items.Skip(at).Take(count)) line.Children.Add(item);
                at += count;
                lines.Add(line);
                key.Children.Add(line);
            }
        };
    }

    private static double Step(double most)
    {
        var raw = most / 4;
        var scale = Math.Pow(10, Math.Floor(Math.Log10(raw)));
        var mantissa = raw / scale;
        return scale * (mantissa <= 1 ? 1 : mantissa <= 2 ? 2 : mantissa <= 5 ? 5 : 10);
    }

    private sealed class PlotScene
    {
        public required Canvas Layer;
        public required double Top;
        public required double Left;
        public required double LabelHeight;
        public required int Span;
        public required double Sample;
        public required List<double> Ticks;
        public required List<Rectangle> Rules;
        public required List<TextBlock> TickLabels;
        public required List<(int Offset, double Wide, TextBlock Label)> Dates;
        public required List<(Rectangle Rect, int Offset, double Cost, double Before)> Bars;

        private Windows.Foundation.Size _placed;

        public void Place(Windows.Foundation.Size size)
        {
            if (size == _placed) return;
            _placed = size;
            var width = size.Width - Left;
            var height = size.Height - LabelHeight - 6;
            if (size.Width < 1 || size.Height < 1 || width < 20 || height < 20) { Layer.Visibility = Visibility.Collapsed; return; }
            Layer.Visibility = Visibility.Visible;

            for (var i = 0; i < Ticks.Count; i++)
            {
                var y = height - Ticks[i] / Top * height;
                Rules[i].Width = width;
                Canvas.SetTop(Rules[i], Math.Min(y, height - 1));
                Canvas.SetTop(TickLabels[i], Math.Clamp(y - LabelHeight / 2, 0, height - LabelHeight / 2));
            }

            var slot = width / Span;
            var bar = Math.Clamp(slot * 0.7, 1, 64);
            var every = 1;
            while (slot * every < Sample) every++;
            foreach (var (rect, offset, cost, before) in Bars)
            {
                rect.Width = bar;
                rect.Height = Math.Max(0, cost / Top * height);
                Canvas.SetLeft(rect, Left + (offset + 0.5) * slot - bar / 2);
                Canvas.SetTop(rect, height - before / Top * height - rect.Height);
            }
            foreach (var (offset, wide, label) in Dates)
            {
                var shown = offset % every == 0;
                label.Visibility = shown ? Visibility.Visible : Visibility.Collapsed;
                if (!shown) continue;
                Canvas.SetLeft(label, Math.Clamp(Left + (offset + 0.5) * slot - wide / 2, Left, Math.Max(Left, size.Width - wide)));
                Canvas.SetTop(label, height + 6);
            }
        }
    }

    private static PlotScene Scene(Canvas layer, TokenReport report, TokenAccountNames names, Func<TokenAccount, Brush> brushOf)
    {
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

        var rule = Themed.Brush("DividerStrokeColorDefaultBrush");
        var rules = new List<Rectangle>();
        for (var i = 0; i < ticks.Count; i++)
        {
            var line = new Rectangle { Height = 1, Fill = rule, IsHitTestVisible = false };
            Canvas.SetLeft(line, axisWidth + 8);
            rules.Add(line);
            layer.Children.Add(line);
            tickLabels[i].Width = axisWidth;
            layer.Children.Add(tickLabels[i]);
        }

        var bars = new List<(Rectangle, int, double, double)>();
        var dates = new List<(int, double, TextBlock)>();
        foreach (var day in days)
        {
            var offset = day.Key.DayNumber - first;
            var before = 0.0;
            foreach (var part in day)
            {
                var description = $"{day.Key:d} · {names.Name(part.Account)} · {TokenText.Dollars(part.Totals.Cost)}";
                var rect = new Rectangle { Fill = brushOf(part.Account) };
                AutomationProperties.SetName(rect, description);
                ToolTipService.SetToolTip(rect, description);
                layer.Children.Add(rect);
                var cost = (double)part.Totals.Cost;
                bars.Add((rect, offset, cost, before));
                before += cost;
            }
            var date = Label(TokenText.Day(day.Key));
            var wide = Measured(date).Width;
            date.Width = wide;
            layer.Children.Add(date);
            dates.Add((offset, wide, date));
        }
        return new PlotScene
        {
            Layer = layer, Top = top, Left = axisWidth + 8, LabelHeight = labelHeight, Span = span,
            Sample = dates[0].Item2 + 10, Ticks = ticks, Rules = rules, TickLabels = tickLabels, Dates = dates, Bars = bars,
        };
    }
}
