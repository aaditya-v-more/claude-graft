using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Windows.ApplicationModel.DataTransfer;

namespace ClaudeGraft;

public sealed partial class AccountsPage : Page
{
    private bool _drawing;
    private List<string> _order = [];
    private object? _drag;
    // A card held still at the edge raises no more drag events, and the page has to keep moving.
    private readonly DispatcherTimer _edgeTimer = new() { Interval = TimeSpan.FromMilliseconds(16) };
    private double _edgeStep;
    private readonly Dictionary<string, ListViewItem> _cards = new();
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
        OrderList.DragItemsStarting += OrderDragStarting;
        OrderList.DragItemsCompleted += OrderDragCompleted;
        // Cards passing under a still pointer raise leave and enter in turn, so entering one resumes the scroll.
        Scroller.AddHandler(DragEnterEvent, new DragEventHandler(ScrollAtEdge), true);
        Scroller.AddHandler(DragOverEvent, new DragEventHandler(ScrollAtEdge), true);
        Scroller.AddHandler(DragLeaveEvent, new DragEventHandler((_, _) => _edgeStep = 0), true);
        _edgeTimer.Tick += (_, _) =>
        {
            if (_drag is null || _edgeStep == 0) _edgeTimer.Stop();
            else ScrollBy(_edgeStep);
        };
        // A list keeps the wheel for itself even with nothing of its own to scroll.
        OrderList.AddHandler(PointerWheelChangedEvent, new PointerEventHandler((_, e) =>
        {
            var wheel = e.GetCurrentPoint(OrderList).Properties;
            if (e.Handled && !wheel.IsHorizontalMouseWheel) ScrollBy(-wheel.MouseWheelDelta);
        }), true);
        Loaded += (_, _) => { _drag = null; _flyoutsOpen = 0; App.SharingChanged += Draw; Draw(); };
        Unloaded += (_, _) => { _drag = null; App.SharingChanged -= Draw; };
    }

    private void Mode_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_drawing && Mode.SelectedIndex >= 0) Save(Mode.SelectedIndex == 0 ? [] : _order);
    }

    private void ReturnSwitch_Toggled(object sender, RoutedEventArgs e)
    {
        if (!_drawing) SaveSharing(sharing => sharing with { ReturnToPreferred = ReturnSwitch.IsOn });
    }

    private void CompactBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_drawing && CompactBox.SelectedIndex is >= 0 and var picked)
            SaveSharing(sharing => sharing with { CompactWith = picked == 0 ? null : PoolCompaction.Writers[picked] });
    }

    private void Save(List<string> order) => SaveSharing(sharing => sharing with { Order = order });

    private void OrderDragStarting(object sender, DragItemsStartingEventArgs e)
    {
        _drag = new object();
        e.Data.RequestedOperation = DataPackageOperation.Move;
    }

    private void OrderDragCompleted(ListViewBase sender, DragItemsCompletedEventArgs e)
    {
        var token = _drag;
        if (token is null) return;
        // ListView needs to finish its drop before we read the new order.
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!ReferenceEquals(_drag, token)) return;
            var keys = OrderList.Items.Cast<ListViewItem>().Select(item => (string)item.Tag).ToList();
            _drag = null;
            if (!keys.SequenceEqual(_order)) Save(keys);
            else Draw();
        });
    }

    private void ScrollAtEdge(object sender, DragEventArgs e)
    {
        if (_drag is null) return;
        var y = e.GetPosition(Scroller).Y;
        _edgeStep = y < 48 ? -8 : y > Scroller.ActualHeight - 48 ? 8 : 0;
        if (_edgeStep != 0) _edgeTimer.Start();
    }

    private void ScrollBy(double step) =>
        Scroller.ChangeView(null, Math.Clamp(Scroller.VerticalOffset + step, 0, Scroller.ScrollableHeight), null, true);

    private void SaveSharing(Func<UsageSharing, UsageSharing> change)
    {
        try { change(UsageSharing.Read()).Save(); }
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
        if (_flyoutsOpen > 0 || _drag is not null) { _stale = true; return; }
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
            var details = keys.ToDictionary(k => k, k => SharingDetails.Read(k, accounts.FirstOrDefault(a => a.Id == k)));
            foreach (var (key, borrower) in AccountOrder.StandaloneBorrowers(sharing,
                         App.SharingResult?.Borrowers, details.Values.Select(d => d.AccountKey)))
                details[key] = SharingDetails.Read(key, borrower: borrower);
            _order = AccountOrder.Order(details.Keys, sharing.Order, Reset, App.SharingName, now);
            Mode.SelectedIndex = sharing.Order.Count == 0 ? 0 : 1;
            Mode.Visibility = _order.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
            ReturnSwitch.IsOn = sharing.ReturnToPreferred;
            ReturnCard.Visibility = SettingsCard.Shown(_order.Count > 1 && sharing.Order.Count > 0);
            CompactBox.SelectedIndex = Math.Max(0, Array.IndexOf(PoolCompaction.Writers, sharing.CompactWith));
            CompactCard.Visibility = SettingsCard.Shown(sharing.Lenders.Values.Any(lenders => lenders.Count > 0));
            ChangingSection.Visibility = SettingsCard.Shown(ReturnCard.Visibility == Visibility.Visible || CompactCard.Visibility == Visibility.Visible);

            var canReorder = _order.Count > 1;
            OrderList.CanDragItems = canReorder;
            OrderList.CanReorderItems = canReorder;
            OrderList.AllowDrop = canReorder;
            var moveHelp = canReorder
                ? L10n.Text("Drag to change its place in the order, or right-click for more ways to move it.")
                : "";

            // A kept switch needs to leave its old row before it can join a new one.
            foreach (var kept in _toggles.Values)
                if (kept.Parent is Panel old) old.Children.Remove(kept);
            foreach (var key in _cards.Keys.Where(key => !details.ContainsKey(key)).ToArray())
            {
                OrderList.Items.Remove(_cards[key]);
                _cards.Remove(key);
            }

            for (var place = 0; place < _order.Count; place++)
            {
                var key = _order[place];
                var name = App.SharingName(key);
                if (!_cards.TryGetValue(key, out var item))
                {
                    item = new ListViewItem { Tag = key };
                    CardGlide.Attach(item);
                    _cards.Add(key, item);
                }
                item.Content = new Border
                {
                    Style = (Style)Resources["Card"],
                    Child = OrderRow(key, name, place, moveHelp, accounts, sharing, details[key], now),
                };
                AutomationProperties.SetName(item, name);
                AutomationProperties.SetAutomationId(item, Spoken.Id("accounts", key, "card"));
                AutomationProperties.SetHelpText(item, moveHelp);
                item.ContextFlyout = canReorder ? MoveMenu(key, place) : null;
                if (place >= OrderList.Items.Count || !item.Equals(OrderList.Items[place]))
                {
                    OrderList.Items.Remove(item);
                    OrderList.Items.Insert(place, item);
                }
            }
            OrderList.Visibility = _order.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            NoAccounts.Visibility = _order.Count == 0 ? Visibility.Visible : Visibility.Collapsed;

            var accountIds = accounts.Select(a => a.Id).ToHashSet();
            foreach (var id in _sections.Keys.Where(id => !accountIds.Contains(id)).ToArray())
            {
                Sections.Children.Remove(_sections[id].Root);
                _sections.Remove(id);
            }
            for (var index = 0; index < accounts.Count; index++)
            {
                var account = accounts[index];
                var host = UpdateAccountSection(account, sharing, accounts, now, details[account.Id].Activity.Current(now));
                if (index >= Sections.Children.Count || !ReferenceEquals(host.Root, Sections.Children[index]))
                {
                    Sections.Children.Remove(host.Root);
                    Sections.Children.Insert(index, host.Root);
                }
            }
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

    private UIElement OrderRow(string key, string name, int place, string moveHelp, IReadOnlyList<PoolAccount> accounts,
        UsageSharing sharing, SharingDetails details, DateTimeOffset now)
    {
        var row = Columns(-1, -1, -1, 1, -1, -1, -1, -1);
        row.Padding = new Thickness(0, 10, 0, 10);
        if (_order.Count > 1)
        {
            var grip = new FontIcon
            {
                Glyph = "\uE76F", FontSize = 14, VerticalAlignment = VerticalAlignment.Center,
                Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
            };
            AutomationProperties.SetAccessibilityView(grip, AccessibilityView.Raw);
            ToolTipService.SetToolTip(grip, moveHelp);
            row.Children.Add(grip);

            var number = At(Secondary((place + 1).ToString(), caption: false), 1);
            // Centred by its ink rather than its line box, which leaves room
            // below for descenders that digits do not have.
            number.TextLineBounds = TextLineBounds.Tight;
            number.Width = 18;
            number.TextAlignment = TextAlignment.Right;
            AutomationProperties.SetAccessibilityView(number, AccessibilityView.Raw);
            row.Children.Add(number);
        }
        row.Children.Add(At(Icon(MainPage.PresetOf(key, accounts), 16), 2));
        var title = At(new TextBlock { Text = name, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center }, 3);
        AutomationProperties.SetAutomationId(title, Spoken.Id("accounts", key, "name"));
        row.Children.Add(title);

        var usage = details.Activity.Current(now);
        var week = At(Secondary(usage == null ? L10n.Text("No usage reported yet")
            : AccountOrder.WeekLine(usage.Week, usage.WeekReset, now)), 4);
        AutomationProperties.SetAutomationId(week, Spoken.Id("accounts", key, "state"));
        row.Children.Add(week);

        var account = accounts.FirstOrDefault(a => a.Id == key);
        if (!UsageSharing.IsExternal(key))
            AddAutoStart(row, key, name, _profiles.GetValueOrDefault(key) ?? key, account);
        row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var extra = Columns(1, -1);
        Grid.SetRow(extra, 1);
        Grid.SetColumnSpan(extra, row.ColumnDefinitions.Count);
        extra.Children.Add(SharingDetails.LastUsed(details.Activity.LastUsedText(now), "accounts." + key));
        extra.Children.Add(At(WeeklyButton(key, name, details.AccountKey, sharing.WeeklyTarget(details.AccountKey)), 1));
        row.Children.Add(extra);
        return row;
    }

    private Button WeeklyButton(string key, string name, string accountKey, int target)
    {
        static string Label(int value) => L10n.Format("Switch at {0}% of the week", value);
        var content = new StackPanel { Spacing = 8, Width = 300 };
        var flyout = new Flyout { Content = content };
        Track(flyout);
        var title = new TextBlock { Text = Label(target), Style = Resource("BodyStrongTextBlockStyle") };
        content.Children.Add(title);
        var slider = new Slider
        {
            Minimum = PoolPolicy.MinimumWeeklyTarget, Maximum = PoolPolicy.DefaultWeeklyTarget,
            StepFrequency = 1, Value = target,
        };
        AutomationProperties.SetName(slider, L10n.Format("Weekly usage for {0}, percent", name));
        AutomationProperties.SetAutomationId(slider, Spoken.Id("accounts", key, "weeklyTarget.percent"));
        slider.ValueChanged += (_, _) => title.Text = Label((int)Math.Round(slider.Value));
        content.Children.Add(slider);
        content.Children.Add(new TextBlock
        {
            Text = L10n.Text("At this percentage, Graft tries other shared accounts first until the week resets. If none has room, it can still use this account up to its usual limits. Choose 50–99%. Set it to 99% for the default. Five-hour and model limits don’t change."),
            TextWrapping = TextWrapping.Wrap, FontSize = 12, Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
        });
        var save = new Button { Content = L10n.Text("Save"), HorizontalAlignment = HorizontalAlignment.Right };
        AutomationProperties.SetAutomationId(save, Spoken.Id("accounts", key, "weeklyTarget.save"));
        save.Click += (_, _) =>
        {
            var value = (int)Math.Round(slider.Value);
            flyout.Hide();
            SaveSharing(sharing => sharing.WithWeeklyTarget(accountKey, value));
        };
        content.Children.Add(save);
        var face = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        face.Children.Add(new TextBlock { Text = Label(target), FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
        face.Children.Add(new FontIcon { Glyph = "\uE70D", FontSize = 8, VerticalAlignment = VerticalAlignment.Center });
        var button = new Button
        {
            Content = face,
            Flyout = flyout,
            Style = Resource("SubtleButtonStyle"),
            // The switch above stops 12 short of the card's edge, and this lines up with it.
            Padding = new Thickness(8, 3, 12, 3),
            Foreground = Themed.Brush(target == PoolPolicy.DefaultWeeklyTarget ? "TextFillColorSecondaryBrush" : "AccentTextFillColorPrimaryBrush"),
        };
        AutomationProperties.SetName(button, name + ", " + Label(target));
        AutomationProperties.SetAutomationId(button, Spoken.Id("accounts", key, "weeklyTarget"));
        return button;
    }

    private MenuFlyout MoveMenu(string key, int place)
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
        return menu;
    }

    private readonly Dictionary<string, ToggleSwitch> _toggles = new();

    private void AddAutoStart(Grid row, string key, string name, string target, PoolAccount? account)
    {
        void SetEnabled(bool enabled)
        {
            if (PoolAccount.IsAccount(key)) PoolAccounts.SetKeepWarm(key, enabled);
            else if (key == UsageSharing.MainKey) { App.Settings.KeepMainWarm = enabled; App.Settings.Save(); }
            else if (Guid.TryParse(key, out var id)) App.Store.SetKeepWarm(id, enabled);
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

    private sealed record AccountSectionHost(StackPanel Root, ContentPresenter Header, Border Card,
        StackPanel Above, UsageMeters Meters, ContentPresenter Below);

    private readonly Dictionary<string, AccountSectionHost> _sections = new();

    private AccountSectionHost UpdateAccountSection(PoolAccount account, UsageSharing sharing, IReadOnlyList<PoolAccount> accounts,
        DateTimeOffset now, Usage? figures)
    {
        if (!_sections.TryGetValue(account.Id, out var host))
        {
            var root = new StackPanel { Spacing = 8 };
            var headerHost = new ContentPresenter { HorizontalContentAlignment = HorizontalAlignment.Stretch };
            var card = new Border { Style = (Style)Resources["Card"], Padding = new Thickness(16, 12, 16, 12) };
            var body = new StackPanel { Spacing = 10 };
            var above = new StackPanel { Spacing = 10 };
            var meters = new UsageMeters("accounts." + account.Id);
            var below = new ContentPresenter { HorizontalContentAlignment = HorizontalAlignment.Stretch };
            body.Children.Add(above);
            body.Children.Add(meters);
            body.Children.Add(below);
            card.Child = body;
            root.Children.Add(headerHost);
            root.Children.Add(card);
            host = new(root, headerHost, card, above, meters, below);
            _sections[account.Id] = host;
        }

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
        if (figures != null)
        {
            var updated = At(Secondary(L10n.Format("Updated {0} from Anthropic", UsageStatus.Ago(figures.Sampled, now))), 3);
            AutomationProperties.SetAutomationId(updated, Spoken.Id("accounts", account.Id, "updated"));
            header.Children.Add(updated);
        }
        host.Header.Content = header;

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
        host.Above.Children.Clear();
        host.Above.Children.Add(titleRow);
        if (account.KeepWarm && AutoStarter.Problem(account.Id) is { } problem)
        {
            var issue = new TextBlock { Text = problem, TextWrapping = TextWrapping.Wrap, Foreground = Themed.Brush("SystemFillColorCautionBrush") };
            AutomationProperties.SetAutomationId(issue, Spoken.Id("accounts", account.Id, "autoStartProblem"));
            host.Above.Children.Add(issue);
        }

        host.Meters.Visibility = figures is null ? Visibility.Collapsed : Visibility.Visible;
        if (figures != null) host.Meters.Show(figures, now);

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
        host.Below.Content = footer;

        return host;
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
            var waiting = new ContentDialog
            {
                Title = L10n.Format("Sign in to {0} again", expected.Name),
                Content = new TextBlock { Text = L10n.Text("Finish signing in in your browser."), TextWrapping = TextWrapping.Wrap },
                CloseButtonText = L10n.Text("Cancel"),
            };
            PoolAccount? account;
            try { account = await Dialogs.SignIn(waiting, XamlRoot, renewing: expected); }
            catch (AccountSignIn.Failure f) { await Warn(L10n.Text("The login was not renewed"), f.Message); return; }
            if (account is null) return;
            try
            {
                if (!PoolAccounts.Renew(expected.Id, account, out var problem))
                {
                    await Warn(L10n.Text("The login was not renewed"), problem);
                    return;
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
            {
                await Warn(L10n.Text("The login was not renewed"), ex.Message);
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
