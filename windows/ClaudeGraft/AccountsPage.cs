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
            var keys = profiles.Keys.Where(k => Graft.Account(profiles[k]) != null).Concat(PoolAccounts.Load().Select(a => a.Id)).Distinct();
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
}
