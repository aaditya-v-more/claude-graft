using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

public sealed class AccountsPage : Page
{
    private readonly ComboBox _mode = new() { Header = L10n.Text("Order of use") };
    private readonly StackPanel _list = new() { Spacing = 12 };
    private bool _drawing;
    private List<string> _order = [];

    public AccountsPage()
    {
        _mode.ItemsSource = new[] { L10n.Text("By weekly reset"), L10n.Text("My order") };
        AutomationProperties.SetAutomationId(_mode, "order.mode");
        _mode.SelectionChanged += (_, _) =>
        {
            if (!_drawing && _mode.SelectedIndex >= 0) Save(_mode.SelectedIndex == 0 ? [] : _order);
        };
        var panel = new StackPanel { Padding = new Thickness(16), Spacing = 16 };
        panel.Children.Add(_mode);
        panel.Children.Add(_list);
        Content = new ScrollViewer { Content = panel };
        Loaded += (_, _) => { App.SharingChanged += Draw; Draw(); };
        Unloaded += (_, _) => App.SharingChanged -= Draw;
    }

    private void Save(List<string> order)
    {
        var sharing = UsageSharing.Load() with { Order = order };
        sharing.Save();
        Draw();
        App.Instance.SyncSharingSoon();
    }

    private void Draw()
    {
        _drawing = true;
        try
        {
            var sharing = UsageSharing.Load();
            var profiles = App.Store.Shortcuts.ToDictionary(s => s.Id.ToString(), s => s.ProfileDir);
            profiles[UsageSharing.MainKey] = GraftPaths.DefaultProfile;
            var status = App.SharingResult?.Status?.Members.ToDictionary(m => m.Id);
            var saved = PoolAccounts.Load().ToDictionary(a => a.Id);
            var keys = profiles.Keys.Where(k => Graft.Account(profiles[k]) != null).Concat(saved.Keys).Distinct();
            var now = DateTimeOffset.Now;
            DateTimeOffset? Reset(string key) => status?.GetValueOrDefault(key)?.Limits?.WeekReset ??
                (profiles.TryGetValue(key, out var profile) ? UsageMonitor.Peek(profile)?.Usage?.WeekReset : null);
            _order = keys.OrderBy(k => sharing.Order.IndexOf(k) is var rank && rank >= 0 ? rank : int.MaxValue)
                .ThenBy(k => PoolPolicy.NextWeekReset(Reset(k), now) ?? DateTimeOffset.MaxValue).ThenBy(App.SharingName).ToList();
            _mode.SelectedIndex = sharing.Order.Count == 0 ? 0 : 1;
            _mode.IsEnabled = _order.Count > 1;
            _list.Children.Clear();
            foreach (var key in _order)
            {
                var row = new StackPanel { Spacing = 4 };
                row.Children.Add(new TextBlock { Text = App.SharingName(key), FontSize = 18 });
                var limits = status?.GetValueOrDefault(key)?.Limits;
                var usage = profiles.TryGetValue(key, out var profile) ? UsageMonitor.Peek(profile)?.Usage ?? Graft.UsageOf(profile) : null;
                if (limits != null || usage != null)
                {
                    var five = limits != null ? (double?)limits.FiveHour * 100 : usage?.FiveHour;
                    var week = limits != null ? limits.Week * 100 : usage!.Week;
                    row.Children.Add(new TextBlock { Text = L10n.Format("5 hours: {0} · Week: {1:N0}%", five?.ToString("N0") + (five.HasValue ? "%" : "—"), week) });
                    if (Reset(key) is { } reset) row.Children.Add(new TextBlock { Text = L10n.Format("Weekly reset: {0:g}", reset.ToLocalTime()) });
                }
                var borrowers = sharing.Lenders.Where(kv => kv.Value.Contains(key)).Select(kv => App.SharingName(kv.Key)).ToList();
                if (borrowers.Count > 0) row.Children.Add(new TextBlock { Text = L10n.Format("Used by {0}", L10n.List(borrowers)), TextWrapping = TextWrapping.Wrap });
                if (profile != null) AddSchedule(row, key, profile);
                else if (saved.TryGetValue(key, out var account)) AddAccountActions(row, account);
                if (_mode.SelectedIndex == 1)
                {
                    var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                    var index = _order.IndexOf(key);
                    void Move(string label, int to)
                    {
                        var button = new Button { Content = label, IsEnabled = to >= 0 && to < _order.Count };
                        AutomationProperties.SetName(button, label + " · " + App.SharingName(key));
                        button.Click += (_, _) =>
                        {
                            var order = _order.ToList();
                            order.Remove(key);
                            order.Insert(to, key);
                            Save(order);
                        };
                        actions.Children.Add(button);
                    }
                    Move(L10n.Text("Move up"), index - 1);
                    Move(L10n.Text("Move down"), index + 1);
                    row.Children.Add(actions);
                }
                _list.Children.Add(row);
            }
        }
        finally { _drawing = false; }
    }

    private void AddAccountActions(StackPanel row, PoolAccount account)
    {
        row.Children.Add(new TextBlock { Text = L10n.Format("Login expires {0:g}", account.Expires.ToLocalTime()) });
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var rename = new Button { Content = L10n.Text("Rename") };
        var remove = new Button { Content = L10n.Text("Remove Account") };
        var title = App.SharingName(account.Id);
        AutomationProperties.SetName(rename, L10n.Format("Rename {0}", title));
        AutomationProperties.SetName(remove, L10n.Format("Remove {0}", title));
        rename.Click += async (_, _) => await Edit(false);
        remove.Click += async (_, _) => await Edit(true);
        actions.Children.Add(rename);
        actions.Children.Add(remove);
        row.Children.Add(actions);

        async Task Edit(bool deleting)
        {
            var name = new TextBox { Text = account.DisplayName ?? account.Name, Header = L10n.Text("Name") };
            var dialog = new ContentDialog
            {
                XamlRoot = XamlRoot, Title = deleting ? L10n.Format("Remove {0}", title) : L10n.Format("Rename {0}", title),
                Content = deleting ? L10n.Text("This removes the account from every profile that uses it.") : name,
                PrimaryButtonText = deleting ? L10n.Text("Remove Account") : L10n.Text("Save"),
                CloseButtonText = L10n.Text("Cancel"), DefaultButton = deleting ? ContentDialogButton.Close : ContentDialogButton.Primary,
            };
            if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
            try
            {
                if (deleting) PoolAccounts.Remove(account.Id);
                else PoolAccounts.Rename(account.Id, name.Text);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Text.Json.JsonException)
            {
                await new ContentDialog { XamlRoot = XamlRoot, Title = L10n.Text("Could not save the account change"),
                    Content = e.Message, CloseButtonText = L10n.Text("Close") }.ShowAsync();
            }
            Draw();
            App.Instance.SyncSharingSoon();
        }
    }

    private void AddSchedule(StackPanel row, string key, string profile)
    {
        var shortcut = App.Store.Shortcuts.FirstOrDefault(s => s.Id.ToString() == key);
        void SetEnabled(bool enabled)
        {
            if (shortcut == null) { App.Settings.KeepMainWarm = enabled; App.Settings.Save(); }
            else { shortcut.KeepWarm = enabled; App.Store.Update(shortcut); }
        }
        var toggle = new ToggleSwitch { Header = L10n.Text("Auto-start"), IsOn = shortcut?.KeepWarm ?? App.Settings.KeepMainWarm };
        toggle.IsEnabled = shortcut == null || App.Store.LoadError is null;
        toggle.Toggled += (_, _) => SetEnabled(toggle.IsOn);
        row.Children.Add(toggle);
        SessionSchedule? schedule;
        try { schedule = SessionSchedule.For(profile); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Text.Json.JsonException) { return; }
        var times = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var picker = new TimePicker { ClockIdentifier = "24HourClock" };
        AutomationProperties.SetName(picker, L10n.Text("Start time"));
        times.Children.Add(picker);
        void Change(int minute, bool add)
        {
            SessionSchedule.Set(profile, minute, add);
            if (add) SetEnabled(true);
            Draw();
        }
        var add = new Button { Content = L10n.Text("Add time"), IsEnabled = toggle.IsEnabled };
        add.Click += (_, _) => Change((int)picker.Time.TotalMinutes, true);
        times.Children.Add(add);
        row.Children.Add(times);
        foreach (var minute in schedule?.Minutes ?? [])
        {
            var remove = new Button { Content = L10n.Format("Remove {0}", TimeOnly.MinValue.AddMinutes(minute).ToShortTimeString()) };
            remove.Click += (_, _) => Change(minute, false);
            row.Children.Add(remove);
        }
    }

}
