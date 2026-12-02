using System.Collections.ObjectModel;
using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace ClaudeGraft;

public sealed record FlyoutAccount(string Name, ImageSource? Icon, string Figures);

public sealed partial class FlyoutView
{
    internal bool OpenForUsage { get; set; }
    public ObservableCollection<ShortcutRow> Listed { get; } = [];

    private void Group_Click(object sender, RoutedEventArgs e)
    {
        App.Settings.UsageByAccount = ReferenceEquals(sender, ByAccount);
        App.Settings.Save();
        UpdateGroups();
        LayoutChanged?.Invoke();
    }

    private void UpdateGroups()
    {
        var lending = UsageSharing.Load().Lenders;
        var shared = lending.Values.Any(list => list.Count > 0);
        var byAccount = App.Settings.UsageByAccount;
        GroupChoice.Visibility = shared ? Visibility.Visible : Visibility.Collapsed;
        ByAccount.IsChecked = byAccount;
        ByClaude.IsChecked = !byAccount;
        var saved = shared ? PoolAccounts.Load() : [];
        var profiles = Rows.ToDictionary(row => row.SharingKey);
        var known = new Dictionary<string, Allowance?>();
        if (shared)
        {
            foreach (var (key, row) in profiles) known[key] = Allowance.ForProfile(row.ProfileDir);
            foreach (var account in saved) known[account.Id] = Allowance.For(account.AccountUuid, account.OrganizationUuid);
        }
        var keys = Allowance.Keys(known);
        var represented = new HashSet<string>();
        var visible = new List<ShortcutRow>();
        foreach (var row in Rows)
        {
            var own = keys.GetValueOrDefault(row.SharingKey, row.SharingKey);
            var first = represented.Add(own);
            if (!shared || !byAccount || first) visible.Add(row);
            var seen = new HashSet<string> { own };
            List<FlyoutAccount> others = [];
            if (!byAccount && lending.TryGetValue(row.SharingKey, out var lenders))
                foreach (var lender in lenders)
                    if (keys.TryGetValue(lender, out var allowance) && seen.Add(allowance))
                    {
                        others.Add(Describe(lender));
                        represented.Add(allowance);
                    }
            row.ShowAccounts(others);
        }
        if (!Listed.SequenceEqual(visible))
        {
            Listed.Clear();
            foreach (var row in visible) Listed.Add(row);
        }
        for (var i = 0; i < Listed.Count; i++) Listed[i].ShowFlyoutRule(i < Listed.Count - 1);
        var alone = saved.Where(a => represented.Add(keys[a.Id])).Select(a => Describe(a.Id)).ToList();
        ExtraAccounts.ItemsSource = alone;
        if (alone.Count > 0)
        {
            ProfileScroller.Visibility = Visibility.Visible;
            if (Listed.Count > 0) Listed[^1].ShowFlyoutRule(true);
        }
        NoProfiles.Visibility = ProfileScroller.Visibility == Visibility.Visible && Listed.Count == 0 && alone.Count == 0
            ? Visibility.Visible : Visibility.Collapsed;

        FlyoutAccount Describe(string key)
        {
            var profile = profiles.GetValueOrDefault(key);
            var name = profile?.Name ?? saved.First(a => a.Id == key).Title(saved);
            var usage = profile is null ? null : UsageMonitor.Peek(profile.ProfileDir)?.Usage;
            var limits = App.SharingResult?.Status?.Members.FirstOrDefault(m => m.Id == key)?.Limits;
            var figures = usage is not null
                ? usage.FiveHour is int five ? L10n.Format("5h {0}% · Week {1}%", five, usage.Week) : L10n.Format("Week {0}%", usage.Week)
                : limits is not null ? L10n.Format("5h {0}% · Week {1}%", Math.Round(limits.FiveHour * 100), Math.Round(limits.Week * 100))
                : L10n.Text("No usage reported yet");
            return new(name, MainPage.PresetIcon(MainPage.PresetOf(key, saved)), figures);
        }
    }
}
