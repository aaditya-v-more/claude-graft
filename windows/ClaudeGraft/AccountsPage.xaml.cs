using System.Diagnostics;
using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace ClaudeGraft;

public sealed partial class AccountsPage : Page
{
    private bool _drawing;
    private List<string> _order = [];
    // A redraw under an open flyout would orphan it, so the redraw waits for it to close.
    private int _flyoutsOpen;
    private bool _stale;
    private bool _signingIn;

    private Dictionary<string, string> _profiles = [];
    private Dictionary<string, PoolMemberStatus>? _status;

    public AccountsPage()
    {
        InitializeComponent();
        NavigationCacheMode = Microsoft.UI.Xaml.Navigation.NavigationCacheMode.Required;
        OrderNote.Text = AccountsText.OrderExplanation;
        Loaded += (_, _) => { _flyoutsOpen = 0; App.SharingChanged += Draw; Draw(); };
        Unloaded += (_, _) => App.SharingChanged -= Draw;
    }

    private void Mode_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_drawing && Mode.SelectedIndex >= 0) Save(Mode.SelectedIndex == 0 ? [] : _order);
    }

    private void Save(List<string> order)
    {
        try { (UsageSharing.Read() with { Order = order }).Save(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            Draw();
            _ = Warn(L10n.Text("Could not save the account change"), ex.Message);
            return;
        }
        Draw();
        App.Instance.SyncSharingSoon();
    }

    private void Draw()
    {
        if (_flyoutsOpen > 0) { _stale = true; return; }
        _stale = false;
        _drawing = true;
        try
        {
            var sharing = UsageSharing.Load();
            var accounts = PoolAccounts.Load();
            _profiles = App.Store.Shortcuts.ToDictionary(s => s.Id.ToString(), s => s.ProfileDir);
            _profiles[UsageSharing.MainKey] = GraftPaths.DefaultProfile;
            _status = App.SharingResult?.Status?.Members.ToDictionary(m => m.Id);
            var keys = _profiles.Keys.Where(k => Graft.Account(_profiles[k]) != null).Concat(accounts.Select(a => a.Id)).Distinct();
            var now = DateTimeOffset.Now;
            _order = AccountOrder.Order(keys, sharing.Order, Reset, App.SharingName, now);
            Mode.SelectedIndex = sharing.Order.Count == 0 ? 0 : 1;
            Mode.Visibility = _order.Count > 1 ? Visibility.Visible : Visibility.Collapsed;

            // The kept switches leave their old rows first, or adding one to a new row throws.
            foreach (var old in Rows.Children.OfType<Panel>())
                foreach (var kept in _toggles.Values) old.Children.Remove(kept);
            Rows.Children.Clear();
            foreach (var (key, place) in _order.Select((k, i) => (k, i)))
                Rows.Children.Add(OrderRow(key, place, accounts));
            OrderCard.Visibility = _order.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            NoAccounts.Visibility = _order.Count == 0 ? Visibility.Visible : Visibility.Collapsed;

            Sections.Children.Clear();
            foreach (var account in accounts) Sections.Children.Add(AccountSection(account, sharing, accounts, now));
        }
        finally { _drawing = false; }
    }

    private DateTimeOffset? Reset(string key) => _status?.GetValueOrDefault(key)?.Limits?.WeekReset ??
        (_profiles.TryGetValue(key, out var profile) ? UsageMonitor.Peek(profile)?.Usage?.WeekReset : null);

    private static TextBlock Secondary(string text, bool caption = true) => new()
    {
        Text = text,
        Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
        FontSize = caption ? 12 : 14,
        TextTrimming = TextTrimming.CharacterEllipsis,
        VerticalAlignment = VerticalAlignment.Center,
    };

    private static Image Icon(string preset, double size)
    {
        var icon = new Image { Source = MainPage.PresetIcon(preset), Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetAccessibilityView(icon, AccessibilityView.Raw);
        return icon;
    }

    /// Auto columns for a negative width, a star column for a positive one.
    private static Grid Columns(params double[] widths)
    {
        var grid = new Grid { ColumnSpacing = 8 };
        foreach (var width in widths)
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = width < 0 ? GridLength.Auto : new GridLength(width, GridUnitType.Star) });
        return grid;
    }

    private static T At<T>(T element, int column) where T : FrameworkElement
    {
        Grid.SetColumn(element, column);
        return element;
    }

    private static Style Resource(string key) => (Style)Application.Current.Resources[key];

    private void Track(FlyoutBase flyout)
    {
        flyout.Opened += (_, _) => _flyoutsOpen++;
        flyout.Closed += (_, _) =>
        {
            _flyoutsOpen = Math.Max(0, _flyoutsOpen - 1);
            if (_flyoutsOpen == 0 && _stale) Draw();
        };
    }

    private UIElement OrderRow(string key, int place, IReadOnlyList<PoolAccount> accounts)
    {
        var name = App.SharingName(key);
        var row = Columns(-1, -1, 1, -1, -1, -1, -1, -1);
        row.Padding = new Thickness(0, 10, 0, 10);
        if (place > 0)
        {
            row.BorderThickness = new Thickness(0, 1, 0, 0);
            row.BorderBrush = Themed.Brush("DividerStrokeColorDefaultBrush");
        }
        if (_order.Count > 1)
        {
            var number = Secondary((place + 1).ToString(), caption: false);
            // Centred by its ink rather than its line box, which leaves room
            // below for descenders that digits do not have.
            number.TextLineBounds = TextLineBounds.Tight;
            number = At(number, 0);
            number.Width = 18;
            number.TextAlignment = TextAlignment.Right;
            AutomationProperties.SetAccessibilityView(number, AccessibilityView.Raw);
            row.Children.Add(number);
        }
        row.Children.Add(At(Icon(MainPage.PresetOf(key, accounts), 16), 1));
        var title = At(new TextBlock { Text = name, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center }, 2);
        AutomationProperties.SetAutomationId(title, Spoken.Id("accounts", key, "name"));
        row.Children.Add(title);

        var week = At(Secondary(WeekLine(key)), 3);
        AutomationProperties.SetAutomationId(week, Spoken.Id("accounts", key, "state"));
        row.Children.Add(week);

        if (_order.Count > 1) row.Children.Add(At(MoveButton(key, name, place), 4));
        var account = accounts.FirstOrDefault(a => a.Id == key);
        AddAutoStart(row, key, name, _profiles.GetValueOrDefault(key) ?? key, account);
        return row;
    }

    private string WeekLine(string key)
    {
        var now = DateTimeOffset.Now;
        var limits = _status?.GetValueOrDefault(key)?.Limits;
        if (limits != null) return AccountOrder.WeekLine((int)Math.Round(limits.Week * 100), limits.WeekReset, now);
        var usage = _profiles.TryGetValue(key, out var profile) ? UsageMonitor.Peek(profile)?.Usage ?? Graft.UsageOf(profile) : null;
        return usage == null ? L10n.Text("No usage reported yet") : AccountOrder.WeekLine(usage.Week, usage.WeekReset, now);
    }

    private Button MoveButton(string key, string name, int place)
    {
        var menu = new MenuFlyout();
        void Item(string text, int to, bool enabled)
        {
            var item = new MenuFlyoutItem { Text = text, IsEnabled = enabled };
            item.Click += (_, _) => Save(AccountOrder.Moved(_order, key, to));
            menu.Items.Add(item);
        }
        Item(L10n.Text("Use First"), 0, place > 0);
        Item(L10n.Text("Move Up"), place - 1, place > 0);
        Item(L10n.Text("Move Down"), place + 1, place < _order.Count - 1);
        Track(menu);
        var button = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 14 },
            Padding = new Thickness(6),
            Style = Resource("SubtleButtonStyle"),
            Flyout = menu,
        };
        ToolTipService.SetToolTip(button, L10n.Text("Change its place in the order"));
        AutomationProperties.SetName(button, L10n.Format("Move {0}", name));
        AutomationProperties.SetAutomationId(button, Spoken.Id("accounts", key, "move"));
        return button;
    }

    private readonly Dictionary<string, ToggleSwitch> _toggles = new();

    private void AddAutoStart(Grid row, string key, string name, string target, PoolAccount? account)
    {
        void SetEnabled(bool enabled)
        {
            if (PoolAccount.IsAccount(key)) PoolAccounts.SetKeepWarm(key, enabled);
            else if (key == UsageSharing.MainKey) { App.Settings.KeepMainWarm = enabled; App.Settings.Save(); }
            else if (App.Store.Shortcuts.FirstOrDefault(s => s.Id.ToString() == key) is { } shortcut)
            {
                var edited = shortcut.Copy();
                edited.KeepWarm = enabled;
                App.Store.Update(edited);
            }
        }
        var current = App.Store.Shortcuts.FirstOrDefault(s => s.Id.ToString() == key);
        // Kept across redraws: a new switch that starts on plays its slide from off.
        if (!_toggles.TryGetValue(key, out var toggle))
        {
            toggle = new ToggleSwitch { OnContent = "", OffContent = "", MinWidth = 0 };
            toggle.Toggled += async (_, _) =>
            {
                if (_drawing) return;
                try { SetEnabled(toggle.IsOn); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
                {
                    Draw();
                    await Warn(L10n.Text("Could not save the account change"), ex.Message);
                }
            };
            AutomationProperties.SetAutomationId(toggle, Spoken.Id("accounts", key, "autoStart"));
            _toggles[key] = toggle;
        }
        var on = account?.KeepWarm ?? current?.KeepWarm ?? App.Settings.KeepMainWarm;
        if (toggle.IsOn != on) toggle.IsOn = on;
        toggle.IsEnabled = current == null || App.Store.LoadError is null;
        AutomationProperties.SetName(toggle, Spoken.KeepWarm(name));

        var label = At(Secondary(L10n.Text("Auto-start")), 5);
        AutomationProperties.SetAccessibilityView(label, AccessibilityView.Raw);
        row.Children.Add(label);
        if (TimesButton(key, name, target, toggle) is { } clock) row.Children.Add(At(clock, 6));
        row.Children.Add(At(toggle, 7));
    }

    private Button? TimesButton(string key, string name, string target, ToggleSwitch toggle)
    {
        SessionSchedule? schedule;
        try { schedule = SessionSchedule.For(target); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Text.Json.JsonException) { return null; }
        var timed = schedule?.Minutes.Count > 0;
        var content = new StackPanel { Spacing = 10, Width = 300 };
        var flyout = new Flyout { Content = content };
        void Build()
        {
            content.Children.Clear();
            List<int> minutes;
            try { minutes = SessionSchedule.For(target)?.Minutes ?? []; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Text.Json.JsonException) { minutes = []; }
            content.Children.Add(new TextBlock { Text = L10n.Format("When {0} starts a session", name), Style = Resource("BodyStrongTextBlockStyle"), TextWrapping = TextWrapping.Wrap });
            if (minutes.Count == 0) content.Children.Add(Secondary(L10n.Text("Whenever the last one runs out"), caption: false));
            foreach (var minute in minutes)
            {
                var clock = TimeOnly.MinValue.AddMinutes(minute).ToShortTimeString();
                var line = Columns(1, -1);
                line.Children.Add(new TextBlock { Text = clock, VerticalAlignment = VerticalAlignment.Center });
                var remove = At(new Button { Content = new FontIcon { Glyph = "", FontSize = 12 }, Style = Resource("SubtleButtonStyle") }, 1);
                AutomationProperties.SetName(remove, L10n.Format("Remove {0}", clock));
                AutomationProperties.SetAutomationId(remove, Spoken.Id("accounts", key, $"time.{minute}.remove"));
                remove.Click += (_, _) => Change(minute, false);
                line.Children.Add(remove);
                content.Children.Add(line);
            }
            var adding = Columns(1, -1);
            var picker = new TimePicker { ClockIdentifier = "24HourClock", Time = TimeSpan.FromHours(6) };
            AutomationProperties.SetName(picker, L10n.Text("Start time"));
            adding.Children.Add(picker);
            var add = At(new Button { Content = L10n.Text("Add time"), IsEnabled = toggle.IsEnabled }, 1);
            AutomationProperties.SetAutomationId(add, Spoken.Id("accounts", key, "time.add"));
            add.Click += (_, _) => Change((int)picker.Time.TotalMinutes, true);
            adding.Children.Add(add);
            content.Children.Add(adding);
            content.Children.Add(new TextBlock
            {
                Text = PoolAccount.IsAccount(key) ? AccountsText.TimesNote + "\n\n" + AccountsText.AccountStartNote : AccountsText.TimesNote,
                TextWrapping = TextWrapping.Wrap,
                FontSize = 12,
                Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
            });
        }
        // Rebuilt in place: a redraw of the page would close the flyout under the pointer.
        async void Change(int minute, bool add)
        {
            try { SessionSchedule.Set(target, minute, add); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
            {
                flyout.Hide();
                await Warn(L10n.Text("Could not save the account change"), ex.Message);
                return;
            }
            if (add) toggle.IsOn = true;
            _stale = true;
            Build();
        }
        Build();
        Track(flyout);
        var button = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 14 },
            Padding = new Thickness(6),
            Style = Resource("SubtleButtonStyle"),
            Flyout = flyout,
            Foreground = Themed.Brush(timed ? "AccentTextFillColorPrimaryBrush" : "TextFillColorSecondaryBrush"),
        };
        ToolTipService.SetToolTip(button, timed ? L10n.Text("Starts its sessions at set times") : L10n.Text("Start its sessions at set times instead"));
        AutomationProperties.SetName(button, L10n.Format("Times {0} starts its sessions at", name));
        AutomationProperties.SetAutomationId(button, Spoken.Id("accounts", key, "times"));
        return button;
    }

    private UIElement AccountSection(PoolAccount account, UsageSharing sharing, IReadOnlyList<PoolAccount> accounts, DateTimeOffset now)
    {
        var limits = _status?.GetValueOrDefault(account.Id)?.Limits;
        var section = new StackPanel { Spacing = 8 };

        var title = account.Title(accounts);
        var header = Columns(-1, -1, 1, -1);
        header.Children.Add(new TextBlock { Text = title, Style = Resource("BodyStrongTextBlockStyle"), VerticalAlignment = VerticalAlignment.Center });
        var info = At(new Button
        {
            Style = Resource("InfoGlyphButton"),
            Content = new FontIcon { Glyph = "", FontSize = 14 },
            Flyout = new Flyout { Content = new TextBlock { Text = AccountsText.AccountExplanation, MaxWidth = 360, TextWrapping = TextWrapping.Wrap } },
        }, 1);
        ToolTipService.SetToolTip(info, L10n.Format("About {0}", title));
        AutomationProperties.SetName(info, L10n.Format("About {0}", title));
        AutomationProperties.SetAutomationId(info, Spoken.Id("accounts", account.Id, "info"));
        header.Children.Add(info);
        if (limits != null)
        {
            var updated = At(Secondary(L10n.Format("Updated {0} from Anthropic", UsageStatus.Ago(limits.Observed, now))), 3);
            AutomationProperties.SetAutomationId(updated, Spoken.Id("accounts", account.Id, "updated"));
            header.Children.Add(updated);
        }
        section.Children.Add(header);

        var card = new Border { Style = (Style)Resources["Card"], Padding = new Thickness(16, 12, 16, 12) };
        var body = new StackPanel { Spacing = 10 };
        card.Child = body;

        var sameAs = account.AccountUuid is null ? null
            : _profiles.Where(p => Graft.Account(p.Value) == account.AccountUuid).Select(p => p.Key).FirstOrDefault();
        var result = App.SharingResult;
        var standing = SharingText.Condition(account.Id, result, false, DateTimeOffset.UtcNow);
        var state = standing.Length == 0 ? L10n.Text("Checking its login…") : char.ToUpper(standing[0]) + standing[1..];
        if (sameAs != null) state = L10n.Format("Same account as {0}", App.SharingName(sameAs)) + " · " + state;
        var titleRow = Columns(-1, 1, -1);
        titleRow.Children.Add(Icon(MainPage.PresetOf(account.Id, accounts), 22));
        titleRow.Children.Add(At(new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis }, 1));
        var stateText = At(Secondary(state), 2);
        if (SharingText.Troubled(account.Id, result, false, DateTimeOffset.UtcNow)) stateText.Foreground = Themed.Brush("SystemFillColorCautionBrush");
        AutomationProperties.SetAutomationId(stateText, Spoken.Id("accounts", account.Id, "state"));
        titleRow.Children.Add(stateText);
        body.Children.Add(titleRow);
        if (account.KeepWarm && AutoStarter.Problem(account.Id) is { } problem)
        {
            var issue = new TextBlock { Text = problem, TextWrapping = TextWrapping.Wrap, Foreground = Themed.Brush("SystemFillColorCautionBrush") };
            AutomationProperties.SetAutomationId(issue, Spoken.Id("accounts", account.Id, "autoStartProblem"));
            body.Children.Add(issue);
        }

        if (limits != null)
        {
            var usage = new Grid { ColumnSpacing = 12, RowSpacing = 8 };
            usage.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(80) });
            usage.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            usage.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });
            usage.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(96) });
            usage.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            usage.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            AddMeter(usage, 0, L10n.Text("5 hours"), limits.FiveHour, limits.FiveHourReset, now, account.Id, "fiveHour");
            AddMeter(usage, 1, L10n.Text("Week"), limits.Week, limits.WeekReset, now, account.Id, "week");
            body.Children.Add(usage);
        }

        var borrowers = sharing.Lenders.Where(kv => kv.Value.Contains(account.Id)).Select(kv => App.SharingName(kv.Key)).ToList();
        var footer = Columns(1, -1, -1, -1);
        var details = new List<string>();
        if (borrowers.Count > 0) details.Add(L10n.Format("Used by {0}", L10n.List(borrowers)));
        details.Add(L10n.Format("Login lasts until {0}", account.Expires.ToLocalTime().ToString("d")));
        footer.Children.Add(Secondary(string.Join(" · ", details)));
        var again = At(new Button { Content = L10n.Text("Sign In Again"), IsEnabled = !_signingIn }, 1);
        ToolTipService.SetToolTip(again, L10n.Text("Replaces this account's login with a new one, for another year"));
        AutomationProperties.SetName(again, L10n.Format("Sign in to {0} again", title));
        AutomationProperties.SetAutomationId(again, Spoken.Id("accounts", account.Id, "signInAgain"));
        again.Click += async (_, _) => await SignInAgain(account);
        var rename = At(new Button { Content = L10n.Text("Rename") }, 2);
        AutomationProperties.SetName(rename, L10n.Format("Rename {0}", title));
        AutomationProperties.SetAutomationId(rename, Spoken.Id("accounts", account.Id, "rename"));
        rename.Click += async (_, _) => await Rename(account, title);
        var remove = At(new Button { Content = L10n.Text("Remove…") }, 3);
        AutomationProperties.SetName(remove, L10n.Format("Remove {0}", title));
        AutomationProperties.SetAutomationId(remove, Spoken.Id("accounts", account.Id, "remove"));
        remove.Click += async (_, _) => await Remove(account, title, borrowers);
        footer.Children.Add(again);
        footer.Children.Add(rename);
        footer.Children.Add(remove);
        body.Children.Add(footer);

        section.Children.Add(card);
        return section;
    }

    private static void AddMeter(Grid grid, int row, string label, double fraction, DateTimeOffset? reset, DateTimeOffset now, string key, string id)
    {
        // A window whose reset has passed has closed with nothing spent in it.
        var percent = reset is { } at && at <= now ? 0 : (int)Math.Round(fraction * 100);
        var bar = new ProgressBar
        {
            Style = Resource("UsageMeter"),
            Maximum = 100,
            Value = percent,
            Foreground = Themed.Brush(UsageLevels.For(percent) switch
            {
                UsageLevel.Critical => "SystemFillColorCriticalBrush",
                UsageLevel.Warning => "SystemFillColorCautionBrush",
                _ => "GraftMeterBrush",
            }),
        };
        AutomationProperties.SetName(bar, L10n.Format("{0} · {1}%", label, percent));
        AutomationProperties.SetAutomationId(bar, Spoken.Id("accounts", key, id));
        var left = Secondary(reset is { } r && Graft.Countdown(r, now) is { } text ? text : "");
        left.TextAlignment = TextAlignment.Right;
        var cells = new FrameworkElement[]
        {
            new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center },
            bar,
            new TextBlock { Text = $"{percent}%", HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center },
            left,
        };
        for (var column = 0; column < cells.Length; column++)
        {
            Grid.SetRow(cells[column], row);
            Grid.SetColumn(cells[column], column);
            if (column > 1) AutomationProperties.SetAccessibilityView(cells[column], AccessibilityView.Raw);
            grid.Children.Add(cells[column]);
        }
    }

    private async Task Warn(string title, string message)
    {
        var dialog = new ContentDialog { Title = title, Content = message, CloseButtonText = L10n.Text("OK") };
        Dialogs.Prepare(dialog, XamlRoot);
        await dialog.ShowAsync();
    }

    private async Task SignInAgain(PoolAccount expected)
    {
        if (_signingIn) return;
        _signingIn = true;
        Draw();
        try
        {
            using var cancel = new CancellationTokenSource();
            var waiting = new ContentDialog
            {
                Title = L10n.Format("Sign in to {0} again", expected.Name),
                Content = new TextBlock { Text = L10n.Text("Finish signing in in your browser."), TextWrapping = TextWrapping.Wrap },
                CloseButtonText = L10n.Text("Cancel"),
            };
            Dialogs.Prepare(waiting, XamlRoot);
            waiting.Closed += (_, _) => cancel.Cancel();
            var signIn = AccountSignIn.Run(null, url => Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose(), cancel.Token, renewing: expected);
            var shown = waiting.ShowAsync().AsTask();
            PoolAccount? account = null;
            string? failure = null;
            try { account = await signIn; }
            catch (OperationCanceledException) { }
            catch (AccountSignIn.Failure f) { failure = f.Message; }
            // Only one dialog may be open at a time, so the warning waits for it to go.
            waiting.Hide();
            await shown;
            if (failure is not null) await Warn(L10n.Text("The account was not added"), failure);
            if (account is null) return;
            try
            {
                if (!PoolAccounts.Renew(expected.Id, account))
                {
                    await Warn(L10n.Text("The account was not added"), L10n.Text("Choose the same account and organization to sign in again."));
                    return;
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
            {
                await Warn(L10n.Text("The account was not added"), ex.Message);
                return;
            }
            App.Instance.SyncSharingSoon();
        }
        finally
        {
            _signingIn = false;
            Draw();
        }
    }

    private async Task Remove(PoolAccount account, string title, IReadOnlyList<string> borrowers)
    {
        var dialog = new ContentDialog
        {
            Title = L10n.Format("Remove “{0}”?", title),
            Content = new TextBlock
            {
                TextWrapping = TextWrapping.Wrap,
                Text = borrowers.Count == 0
                    ? L10n.Text("Its login is deleted from this PC. Signing in again brings it back.")
                    : L10n.Format("It is taken out of {0}, and its login is deleted from this PC. Signing in again brings it back.", L10n.List(borrowers)),
            },
            PrimaryButtonText = L10n.Text("Remove Account"),
            CloseButtonText = L10n.Text("Cancel"),
            DefaultButton = ContentDialogButton.Close,
        };
        Dialogs.Prepare(dialog, XamlRoot);
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        try { PoolAccounts.Remove(account.Id); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            await Warn(L10n.Text("Shared usage was left as it was"), ex.Message);
            return;
        }
        Draw();
        App.Instance.SyncSharingSoon();
    }

    private async Task Rename(PoolAccount account, string title)
    {
        var name = new TextBox { Text = account.DisplayName ?? account.Name, Header = L10n.Text("Name") };
        var dialog = new ContentDialog
        {
            Title = L10n.Format("Rename {0}", title),
            Content = name,
            PrimaryButtonText = L10n.Text("Save"),
            CloseButtonText = L10n.Text("Cancel"),
            DefaultButton = ContentDialogButton.Primary,
        };
        Dialogs.Prepare(dialog, XamlRoot);
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        try { PoolAccounts.Rename(account.Id, name.Text); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
        {
            await Warn(L10n.Text("Could not save the account change"), ex.Message);
            return;
        }
        Draw();
        App.Instance.SyncSharingSoon();
    }
}
