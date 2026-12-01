using ClaudeGraft.Core;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace ClaudeGraft;

internal static class DailyCostChart
{
    public static FrameworkElement Create(List<TokenAnalytics.Row> entries)
    {
        var days = TokenAnalytics.DailyCosts(entries, TimeZoneInfo.Local);
        var accounts = entries.GroupBy(r => r.Account).OrderByDescending(g => g.Sum(r => r.Answer.ApiCost() ?? 0))
            .ThenBy(g => g.Key).Select(g => g.Key).ToList();
        var colors = new[] { Colors.SteelBlue, Colors.Coral, Colors.MediumSeaGreen, Colors.MediumPurple, Colors.Goldenrod, Colors.DeepPink };
        var chart = new StackPanel { Spacing = 8 };
        AutomationProperties.SetName(chart, L10n.Text("API equivalent by day"));
        AutomationProperties.SetAutomationId(chart, "analytics.days");
        var bars = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var maximum = days.Values.Max(d => d.Values.Sum());
        chart.Children.Add(new TextBlock { Text = L10n.Text("API equivalent by day") });
        chart.Children.Add(new TextBlock { Text = $"US$ {maximum:N2}" });
        foreach (var (date, costs) in days)
        {
            var column = new StackPanel { Spacing = 4 };
            var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom };
            var plot = new Grid { Height = 140 };
            plot.Children.Add(stack);
            foreach (var name in accounts.Where(costs.ContainsKey))
            {
                var cost = costs[name];
                var description = $"{date:d} · {name} · US$ {cost:N2}";
                var segment = new Border { Width = 28, Height = maximum > 0 ? (double)(cost / maximum) * 140 : 0,
                    Background = new SolidColorBrush(colors[accounts.IndexOf(name) % colors.Length]) };
                AutomationProperties.SetName(segment, description);
                ToolTipService.SetToolTip(segment, description);
                stack.Children.Add(segment);
            }
            column.Children.Add(plot);
            column.Children.Add(new TextBlock { Text = date.ToString("d"), FontSize = 11 });
            bars.Children.Add(column);
        }
        chart.Children.Add(new ScrollViewer { Content = bars, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollMode = ScrollMode.Enabled, VerticalScrollMode = ScrollMode.Disabled });
        foreach (var name in accounts)
        {
            var key = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            key.Children.Add(new Border { Height = 10, Width = 10, Background = new SolidColorBrush(colors[accounts.IndexOf(name) % colors.Length]) });
            key.Children.Add(new TextBlock { Text = name });
            chart.Children.Add(key);
        }
        return chart;
    }
}
