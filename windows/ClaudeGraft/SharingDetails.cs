using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

/// The same allowance can appear under Accounts and on several borrowers.
/// Share the reading, not the controls: each row has its own visual parent.
internal sealed record SharingDetails(string AccountKey, Allowance? Identity, AccountActivity Activity)
{
    public static SharingDetails Read(string key, PoolAccount? account = null, BorrowerAccount? borrower = null)
    {
        var profile = MainPage.ProfileOf(key);
        var disk = profile is null ? null : Graft.UsageOf(profile);
        var identity = borrower != null ? Allowance.For(borrower.Id, borrower.Organization)
            : profile is null ? Allowance.For(account?.AccountUuid, account?.OrganizationUuid)
            : Allowance.For(Graft.Account(profile), disk?.Organization);
        var accountKey = PoolMember.KeyFor(key, identity?.Account, identity?.Organization);
        var activity = App.Sharing.History.Get(accountKey);
        if (profile != null && identity != null)
        {
            activity = activity.Latest(disk);
            if (UsageMonitor.Peek(profile)?.Usage is { } live && (live.Organization == null ||
                string.Equals(live.Organization, identity.Organization, StringComparison.OrdinalIgnoreCase)))
                activity = activity.Latest(live);
        }
        else if (account != null && App.Sharing.PollOf(key).Limits is { } poll)
            activity = activity.Latest(AnsweringAccount.FromLimits(poll));
        return new(accountKey, identity, activity);
    }

    private static TextBlock Caption(string text) => new()
    {
        Text = text, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis,
        Foreground = Themed.Brush("TextFillColorSecondaryBrush"), VerticalAlignment = VerticalAlignment.Center,
    };

    public static Grid LastUsed(string text, string id)
    {
        var row = new Grid { ColumnSpacing = 6, HorizontalAlignment = HorizontalAlignment.Left };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var label = Caption(text);
        AutomationProperties.SetAutomationId(label, id + ".lastUsed");
        row.Children.Add(label);
        var info = new Button
        {
            Style = (Style)Application.Current.Resources["InfoGlyphButton"],
            Content = new FontIcon { Glyph = "", FontSize = 14 },
            Flyout = new Flyout { Content = new TextBlock
            {
                Text = L10n.Text("Local time when this account last answered through Graft on this PC. Chats on claude.ai, mobile apps, cloud routines and requests outside the relay don’t count."),
                MaxWidth = 340, TextWrapping = TextWrapping.Wrap,
            } },
        };
        AutomationProperties.SetName(info, L10n.Text("About last used"));
        AutomationProperties.SetAutomationId(info, id + ".lastUsedInfo");
        ToolTipService.SetToolTip(info, L10n.Text("About last used"));
        Grid.SetColumn(info, 1);
        row.Children.Add(info);
        return row;
    }

    public static StackPanel Lender(AccountActivity activity, string id)
    {
        var now = DateTimeOffset.Now;
        var figures = activity.Current(now);
        var details = new StackPanel { Spacing = 6, Margin = new Thickness(0, 6, 0, 0) };
        var line = new Grid { ColumnSpacing = 8 };
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.Children.Add(LastUsed(activity.LastUsedText(now), id));
        var updated = Caption(figures is null ? L10n.Text("No usage reported yet")
            : L10n.Format("Updated {0}", UsageStatus.Ago(figures.Sampled, now)));
        Grid.SetColumn(updated, 1);
        line.Children.Add(updated);
        details.Children.Add(line);
        if (figures != null) details.Children.Add(Meters(figures, now, id));
        return details;
    }

    public static Grid Meters(Usage figures, DateTimeOffset now, string id)
    {
        var grid = new Grid { ColumnSpacing = 12, RowSpacing = 8 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(80) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(96) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        if (figures.FiveHour is int five)
            Meter(0, L10n.Text("5 hours"), five, figures.FiveHourReset, "fiveHour");
        else
        {
            var none = Caption(L10n.Text("No five-hour limit"));
            Grid.SetColumnSpan(none, 4);
            grid.Children.Add(none);
        }
        Meter(1, L10n.Text("Week"), figures.Week, figures.WeekReset, "week");
        return grid;

        void Meter(int row, string label, int percent, DateTimeOffset? reset, string window)
        {
            var bar = new ProgressBar
            {
                Style = (Style)Application.Current.Resources["UsageMeter"],
                Maximum = 100, Value = percent, Foreground = ShortcutRow.MeterBrush(percent),
            };
            var left = reset is { } at ? Graft.Countdown(at, now) : null;
            AutomationProperties.SetName(bar, left == null ? L10n.Format("{0} · {1}%", label, percent)
                : L10n.Format("{0} · {1}% · resets in {2}", label, percent, left));
            AutomationProperties.SetAutomationId(bar, id + "." + window);
            var countdown = Caption(left ?? "");
            countdown.TextAlignment = TextAlignment.Right;
            var cells = new FrameworkElement[]
            {
                new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center },
                bar,
                new TextBlock { Text = $"{percent}%", HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center },
                countdown,
            };
            for (var column = 0; column < cells.Length; column++)
            {
                Grid.SetRow(cells[column], row);
                Grid.SetColumn(cells[column], column);
                if (column != 1) AutomationProperties.SetAccessibilityView(cells[column], AccessibilityView.Raw);
                grid.Children.Add(cells[column]);
            }
        }
    }
}
