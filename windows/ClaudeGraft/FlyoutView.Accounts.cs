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

    private EventHandler<object>? _groupStep;

    /// The pill slides, a picture of the old list fades out over the new one fading in, and the list's
    /// height eases between the two. The window is already as tall as the taller grouping, so only the
    /// panel's cut moves, as the body resizes.
    private async void Group_Click(object sender, RoutedEventArgs e)
    {
        var byAccount = ReferenceEquals(sender, ByAccount);
        if (byAccount == App.Settings.UsageByAccount && _groupStep is null) return;
        App.Settings.UsageByAccount = byAccount;
        App.Settings.Save();
        if (_groupStep is not null) Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= _groupStep;
        _groupStep = null;
        var pill = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(Pill);
        var list = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(ProfileScroller);
        var from = PillX();
        var to = byAccount ? 0f : PillStride();
        var swap = ++_groupSwap;

        var before = ProfileScroller.ActualHeight;
        var picture = new Microsoft.UI.Xaml.Media.Imaging.RenderTargetBitmap();
        try { await picture.RenderAsync(ProfileScroller); } catch (ArgumentException) { picture = null; }
        if (swap != _groupSwap) return;
        OldList.Source = picture;
        OldList.Width = ProfileScroller.ActualWidth;
        OldList.Height = before;
        OldList.Opacity = 1;

        UpdateGroups(placePill: false);
        ProfileScroller.Height = double.NaN;
        // The new rows have no templates until a layout pass, and measured before one they come out short.
        ProfileScroller.UpdateLayout();
        ProfileScroller.Measure(new Windows.Foundation.Size(ProfileScroller.ActualWidth, double.PositiveInfinity));
        var after = ProfileScroller.DesiredSize.Height;
        // Should the measure on opening have come out short, the window grows here, once, not at the end.
        var need = NaturalBodyHeight() + 2 * ShadowMargin;
        var grow = need > Host.MinHeight + 0.5;
        if (grow) Host.MinHeight = need;
        ProfileScroller.Height = before;
        if (grow) LayoutChanged?.Invoke();
        list.Opacity = 0;

        var started = DateTime.UtcNow;
        _groupStep = (_, _) =>
        {
            var t = Math.Min(1, (DateTime.UtcNow - started).TotalMilliseconds / Motion.Ms(200));
            var eased = 1 - Math.Pow(1 - t, 3);
            pill.Properties.InsertVector3("Translation", new System.Numerics.Vector3(from + (to - from) * (float)eased, 0, 0));
            list.Opacity = (float)eased;
            OldList.Opacity = 1 - eased;
            var height = before + (after - before) * eased;
            ProfileScroller.Height = height;
            // The picture keeps the old list's height; cut to the list's moving height, or it draws over
            // the section below.
            OldList.Clip = new Microsoft.UI.Xaml.Media.RectangleGeometry { Rect = new Windows.Foundation.Rect(0, 0, OldList.Width, Math.Min(before, height)) };
            if (t < 1) return;
            Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= _groupStep;
            _groupStep = null;
            ProfileScroller.Height = double.NaN;
            OldList.Source = null;
            OldList.Clip = null;
            // Always refit at the end, so a height measured wrong at the start cannot leave the window wrong.
            LayoutChanged?.Invoke();
        };
        Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += _groupStep;
    }
    private int _groupSwap;

    private void PlaceOnce(object? sender, object e)
    {
        if (ByClaude.ActualOffset.X <= 0) return;
        GroupChoice.LayoutUpdated -= PlaceOnce;
        PlacePill();
    }

    private float PillStride() => (float)(ByClaude.ActualOffset.X - ByAccount.ActualOffset.X);

    private float PillX()
    {
        Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.SetIsTranslationEnabled(Pill, true);
        return Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(Pill).Properties
            .TryGetVector3("Translation", out var at) == Microsoft.UI.Composition.CompositionGetValueStatus.Succeeded ? at.X : 0;
    }

    private void PlacePill()
    {
        PillX();
        var x = App.Settings.UsageByAccount ? 0f : PillStride();
        Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(Pill).Properties
            .InsertVector3("Translation", new System.Numerics.Vector3(x, 0, 0));
    }

    private void UpdateGroups(bool placePill = true)
    {
        if (placePill && _groupStep is null)
        {
            // Before its first layout the second half has no offset to slide to.
            if (ByClaude.ActualOffset.X > 0) PlacePill();
            else { GroupChoice.LayoutUpdated -= PlaceOnce; GroupChoice.LayoutUpdated += PlaceOnce; }
        }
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
