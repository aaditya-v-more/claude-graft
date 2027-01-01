using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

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

    internal static TextBlock Caption(string text) => new()
    {
        Text = text, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis,
        Foreground = Themed.Brush("TextFillColorSecondaryBrush"), VerticalAlignment = VerticalAlignment.Center,
    };

    public static Grid LastUsed(string text, string id) => LastUsed(text, id, out _);

    internal static Grid LastUsed(string text, string id, out TextBlock label)
    {
        var row = new Grid { ColumnSpacing = 6, HorizontalAlignment = HorizontalAlignment.Left };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        label = Caption(text);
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
}

/// Kept across refreshes so each bar updates in place without replaying its entrance.
internal sealed class LenderDetails : StackPanel
{
    private readonly TextBlock _lastUsed;
    private readonly TextBlock _updated;
    private readonly UsageMeters _meters;

    public LenderDetails(string id)
    {
        Spacing = 6;
        Margin = new Thickness(0, 6, 0, 0);
        var line = new Grid { ColumnSpacing = 8 };
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.Children.Add(SharingDetails.LastUsed("", id, out _lastUsed));
        _updated = SharingDetails.Caption("");
        Grid.SetColumn(_updated, 1);
        line.Children.Add(_updated);
        Children.Add(line);
        _meters = new UsageMeters(id);
        Children.Add(_meters);
    }

    public void Show(AccountActivity activity)
    {
        var now = DateTimeOffset.Now;
        var figures = activity.Current(now);
        var secondary = Themed.Brush("TextFillColorSecondaryBrush");
        _lastUsed.Text = activity.LastUsedText(now);
        _lastUsed.Foreground = secondary;
        _updated.Text = figures is null ? L10n.Text("No usage reported yet")
            : L10n.Format("Updated {0}", UsageStatus.Ago(figures.Sampled, now));
        _updated.Foreground = secondary;
        _meters.Visibility = figures is null ? Visibility.Collapsed : Visibility.Visible;
        if (figures != null) _meters.Show(figures, now);
    }
}

internal sealed class UsageMeters : Grid
{
    private sealed record MeterRow(TextBlock Label, ProgressBar Bar, TextBlock Percent, TextBlock Countdown);

    private readonly TextBlock _none;
    private readonly MeterRow _five;
    private readonly MeterRow _week;

    public UsageMeters(string id)
    {
        ColumnSpacing = 12;
        RowSpacing = 8;
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(80) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(96) });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _none = SharingDetails.Caption(L10n.Text("No five-hour limit"));
        SetColumnSpan(_none, 4);
        Children.Add(_none);
        _five = AddMeter(0, id, "fiveHour");
        _week = AddMeter(1, id, "week");
    }

    private MeterRow AddMeter(int row, string id, string window)
    {
        var label = new TextBlock { VerticalAlignment = VerticalAlignment.Center };
        var bar = new ProgressBar
        {
            Style = (Style)Application.Current.Resources["UsageMeter"],
            Maximum = 100,
        };
        AutomationProperties.SetAutomationId(bar, id + "." + window);
        var percent = new TextBlock { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        var countdown = SharingDetails.Caption("");
        countdown.TextAlignment = TextAlignment.Right;
        var cells = new FrameworkElement[] { label, bar, percent, countdown };
        for (var column = 0; column < cells.Length; column++)
        {
            SetRow(cells[column], row);
            SetColumn(cells[column], column);
            if (column != 1) AutomationProperties.SetAccessibilityView(cells[column], AccessibilityView.Raw);
            Children.Add(cells[column]);
        }
        return new(label, bar, percent, countdown);
    }

    public void Show(Usage figures, DateTimeOffset now)
    {
        var secondary = Themed.Brush("TextFillColorSecondaryBrush");
        if (figures.FiveHour is int five)
        {
            _none.Visibility = Visibility.Collapsed;
            ShowRow(_five, L10n.Text("5 hours"), five, figures.FiveHourReset, now, secondary);
        }
        else
        {
            _none.Text = L10n.Text("No five-hour limit");
            _none.Foreground = secondary;
            _none.Visibility = Visibility.Visible;
            HideRow(_five);
        }
        ShowRow(_week, L10n.Text("Week"), figures.Week, figures.WeekReset, now, secondary);
    }

    private static void HideRow(MeterRow row)
    {
        row.Label.Visibility = Visibility.Collapsed;
        row.Bar.Visibility = Visibility.Collapsed;
        row.Percent.Visibility = Visibility.Collapsed;
        row.Countdown.Visibility = Visibility.Collapsed;
    }

    private static void ShowRow(MeterRow row, string label, int percent, DateTimeOffset? reset, DateTimeOffset now, Brush secondary)
    {
        row.Label.Visibility = Visibility.Visible;
        row.Bar.Visibility = Visibility.Visible;
        row.Percent.Visibility = Visibility.Visible;
        row.Countdown.Visibility = Visibility.Visible;
        row.Label.Text = label;
        row.Bar.Value = percent;
        row.Bar.Foreground = ShortcutRow.MeterBrush(percent);
        var left = reset is { } at ? Graft.Countdown(at, now) : null;
        AutomationProperties.SetName(row.Bar, left == null ? L10n.Format("{0} · {1}%", label, percent)
            : L10n.Format("{0} · {1}% · resets in {2}", label, percent, left));
        row.Percent.Text = $"{percent}%";
        row.Countdown.Text = left ?? "";
        row.Countdown.Foreground = secondary;
    }
}
