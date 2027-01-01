using System.Collections.ObjectModel;
using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace ClaudeGraft;

public sealed record FlyoutAccount(string Name, ImageSource? Icon, string Figures);

/// An account with no profile on this PC, its figures as the relay last heard them.
public sealed class FlyoutStandalone(string key, string name, ImageSource? icon) : System.ComponentModel.INotifyPropertyChanged
{
    public string Key { get; } = key;
    public string Name { get; } = name;
    public ImageSource? Icon { get; } = icon;
    /// What its saved figures are kept under.
    internal string AccountKey { get; set; } = key;
    private PoolLimits? Limits;
    private SharedUsage.AccountPoll Poll = SharedUsage.AccountPoll.None;
    private bool LoginUsable;
    private bool InRelay;

    public event System.ComponentModel.PropertyChangedEventHandler? PropertyChanged;

    /// Kept across refreshes so its bars stay put, sweeping only when a new reading moves its figures, as a profile row's do.
    public int Pulse { get; private set; }

    // Hidden, never taken out: measuring both groupings on opening gave a card put back new bars, and they swept.
    public Visibility CardVisibility { get; private set; } = Visibility.Collapsed;

    internal void SetShown(bool shown)
    {
        var visibility = shown ? Visibility.Visible : Visibility.Collapsed;
        if (visibility == CardVisibility) return;
        CardVisibility = visibility;
        PropertyChanged?.Invoke(this, new(nameof(CardVisibility)));
    }

    private DateTimeOffset? _read;

    /// Only a new read of the endpoint sweeps, and only in sight: a figure the relay
    /// heard, or one that landed while the flyout was shut, takes its place quietly.
    internal void Show(PoolLimits? limits, SharedUsage.AccountPoll poll, bool loginUsable, bool inRelay, bool sweep)
    {
        var read = poll.Limits?.Observed;
        var known = Limits is not null;
        var was = (FiveHourValue, Week);
        (Limits, Poll, LoginUsable, InRelay) = (limits, poll, loginUsable, inRelay);
        if (sweep && known && read is not null && read != _read && was != (FiveHourValue, Week)) Pulse++;
        _read = read;
        PropertyChanged?.Invoke(this, new(string.Empty));
    }

    internal void LayoutSettingChanged() => PropertyChanged?.Invoke(this, new(string.Empty));

    // Lit when the relay holds a login for the account that Anthropic has not refused.
    private bool Ready => LoginUsable && InRelay && Poll.Refusal?.Kind != RefusalKind.LoginRefused;
    public Brush StatusBrush => Ready
        ? new SolidColorBrush(Windows.UI.Color.FromArgb(0xFF, 0x6C, 0xCB, 0x5A))
        : new SolidColorBrush(Windows.UI.Color.FromArgb(0x66, 0x88, 0x88, 0x88));
    public string StatusLabel => Ready ? L10n.Text("Signed in and ready for the relay") : L10n.Text("Not signed in or not reachable by the relay");
    public string SpokenName => $"{Name}, {StatusLabel}";

    private UsageStatus.Line? Status => UsageStatus.Describe(new UsageEntry
    {
        Usage = Limits is null ? null : new Usage { FiveHour = FiveHourValue, Week = Week, Sampled = Limits.Observed },
        IsLive = true,
        UpdatedAt = Limits?.Observed,
        Refusal = !LoginUsable ? new UsageRefusal { Kind = RefusalKind.NoLogin }
            // A refused check is no news while the relay keeps hearing current figures.
            : Poll.Refusal is { Kind: RefusalKind.RateLimited } && Limits is not null && DateTimeOffset.UtcNow - Limits.Observed < UsageStatus.StaleAfter ? null
            : Poll.Refusal,
    }, Poll.Fetching, DateTimeOffset.UtcNow, addedAccount: true);
    public string UsageStatusText => Status?.Text ?? "";
    public Visibility UsageStatusVisibility => Status is { IsWarning: false } ? Visibility.Visible : Visibility.Collapsed;
    public Visibility UsageWarningVisibility => Status is { IsWarning: true } ? Visibility.Visible : Visibility.Collapsed;
    public bool Fetching => Poll.Fetching;
    public Visibility FetchingVisibility => Poll.Fetching ? Visibility.Visible : Visibility.Collapsed;

    private int? FiveHourValue => Limits is null || Limits.HasFiveHour == false ? null : (int)Math.Round(Limits.FiveHour * 100);
    public int FiveHour => FiveHourValue ?? 0;
    public int Week => Limits is null ? 0 : (int)Math.Round(Limits.Week * 100);
    public Visibility BarsVisibility => Limits is null ? Visibility.Collapsed : Visibility.Visible;
    public Visibility NoUsageVisibility => Limits is null ? Visibility.Visible : Visibility.Collapsed;
    public Visibility FiveHourVisibility => FiveHourValue is null ? Visibility.Collapsed : Visibility.Visible;
    public string FiveHourPercent => $"{FiveHour}%";
    public string WeekPercent => $"{Week}%";
    public Brush FiveHourBrush => ShortcutRow.MeterBrush(FiveHour);
    public Brush WeekBrush => ShortcutRow.MeterBrush(Week);
    public Brush FiveHourFigureBrush => ShortcutRow.FigureBrush(FiveHour);
    public Brush WeekFigureBrush => ShortcutRow.FigureBrush(Week);
    public string FiveHourResets => ShortcutRow.Resets(ShortcutRow.Left(Limits?.FiveHourReset));
    public string WeekResets => ShortcutRow.Resets(ShortcutRow.Left(PoolPolicy.NextWeekReset(Limits?.WeekReset, DateTimeOffset.UtcNow)));
    public Visibility FiveHourResetsVisibility => FiveHourVisibility == Visibility.Visible && FiveHourResets.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    public Visibility WeekResetsVisibility => WeekResets.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    public string FiveHourText => FiveHourLeft.Length > 0
        ? L10n.Format("{0} · {1}% · resets in {2}", L10n.Text("5 hours"), FiveHour, FiveHourLeft) : L10n.Format("{0} · {1}%", L10n.Text("5 hours"), FiveHour);
    public string WeekText => WeekLeft.Length > 0
        ? L10n.Format("{0} · {1}% · resets in {2}", L10n.Text("Week"), Week, WeekLeft) : L10n.Format("{0} · {1}%", L10n.Text("Week"), Week);
    public string FiveHourLeft => ShortcutRow.Left(Limits?.FiveHourReset);
    public string WeekLeft => ShortcutRow.Left(PoolPolicy.NextWeekReset(Limits?.WeekReset, DateTimeOffset.UtcNow));
    public GridLength FiveHourColumn => FiveHourVisibility == Visibility.Visible ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
    public Visibility ComfortableVisibility => App.Settings.FlyoutLayout == FlyoutLayout.Comfortable ? Visibility.Visible : Visibility.Collapsed;
    public Visibility CompactVisibility => App.Settings.FlyoutLayout == FlyoutLayout.Compact ? Visibility.Visible : Visibility.Collapsed;
}

public sealed partial class FlyoutView
{
    internal bool OpenForUsage { get; set; }
    public ObservableCollection<ShortcutRow> Listed { get; } = [];
    private readonly ObservableCollection<FlyoutStandalone> _standalone = [];

    private EventHandler<object>? _groupStep;

    // Only while scrolled, so a list at rest has no edge under the switcher; never part-way, which HDR would lighten. Kept current from
    // layout too: an offset kept from the last opening arrives with no view-change event.
    private void ProfileScroller_ViewChanging(object? sender, Microsoft.UI.Xaml.Controls.ScrollViewerViewChangingEventArgs e) =>
        BandShadow.Opacity = (e.NextView.VerticalOffset > 0 ? 1 : 0);

    private void ProfileScroller_ViewChanged(object? sender, Microsoft.UI.Xaml.Controls.ScrollViewerViewChangedEventArgs e) =>
        BandShadow.Opacity = (ProfileScroller.VerticalOffset > 0 ? 1 : 0);

    private void ProfileScroller_LayoutUpdated(object? sender, object e) =>
        BandShadow.Opacity = (ProfileScroller.VerticalOffset > 0 ? 1 : 0);

    /// The pill slides, a picture of the old list fades out over the new one fading in, and the list's
    /// height eases between the two. The window is already as tall as the taller grouping, so only the
    /// panel's cut moves, as the body resizes.
    private async void Group_Click(object sender, RoutedEventArgs e)
    {
        var byAccount = ReferenceEquals(sender, ByAccount);
        // A switch made mid-swap waits for it: a picture taken of a list half faded in shows it whole,
        // and the regrouped rows jumped in over the fade.
        if (_regrouping) { _queuedGroup = byAccount; return; }
        if (byAccount == App.Settings.UsageByAccount) return;
        _regrouping = true;
        App.Settings.UsageByAccount = byAccount;
        App.Settings.Save();
        var pill = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(Pill);
        var list = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(ProfileScroller);
        var from = PillX();
        var to = byAccount ? 0f : PillStride();

        var before = ProfileScroller.ActualHeight;
        var picture = new Microsoft.UI.Xaml.Media.Imaging.RenderTargetBitmap();
        // A hidden window never finishes the picture, and a swap waiting on it would hold every later one.
        var render = picture.RenderAsync(ProfileScroller).AsTask();
        if (await Task.WhenAny(render, Task.Delay(150)) != render || render.IsFaulted) picture = null;
        OldList.Source = picture;
        OldList.Width = ProfileScroller.ActualWidth;
        OldList.Height = before;
        OldList.Opacity = 1;

        UpdateGroups(placePill: false);
        EaseList(before, (eased, height) =>
        {
            pill.Properties.InsertVector3("Translation", new System.Numerics.Vector3(from + (to - from) * (float)eased, 0, 0));
            list.Opacity = (float)eased;
            OldList.Opacity = 1 - eased;
            // The picture keeps the old list's height; cut to the list's moving height, or it draws over
            // the section below.
            OldList.Clip = new Microsoft.UI.Xaml.Media.RectangleGeometry { Rect = new Windows.Foundation.Rect(0, 0, OldList.Width, Math.Min(before, height)) };
        });
    }

    /// Whether the window is up and at rest, so a change of height may be eased.
    internal Func<bool>? AtRest { get; set; }
    private bool _changedMidEase;

    /// Makes a change that may resize the list, and eases the panel to the new height instead of snapping to it.
    private void Reshape(Action change)
    {
        if (_regrouping) { change(); _changedMidEase = true; return; }
        if (!OpenForUsage || IsMoving || AtRest?.Invoke() != true) { change(); LayoutChanged?.Invoke(); return; }
        var before = ProfileScroller.ActualHeight;
        change();
        _regrouping = true;
        EaseList(before, null);
    }

    /// Eases the list's height from what it was to what it now needs; the caller has set _regrouping.
    private void EaseList(double before, Action<double, double>? step)
    {
        ProfileScroller.Height = double.NaN;
        // The new rows have no templates until a layout pass, and measured before one they come out short.
        ProfileScroller.UpdateLayout();
        // The new grouping caps the list at its own three Claudes; found now, so the height eases to it
        // rather than jumping when the cap is refit at the end.
        FitTo(_fitHeight, regrouping: true);
        var cap = ProfileScroller.MaxHeight;
        ProfileScroller.MaxHeight = double.PositiveInfinity;
        ProfileScroller.Measure(new Windows.Foundation.Size(ProfileScroller.ActualWidth, double.PositiveInfinity));
        var after = Math.Min(ProfileScroller.DesiredSize.Height, cap);
        // Should the measure on opening have come out short, the window grows here, once, not at the end;
        // measured with the list at the height it is heading for, not uncapped.
        ProfileScroller.Height = after;
        var need = NaturalBodyHeight() + 2 * ShadowMargin;
        var grow = need > Host.MinHeight + 0.5;
        if (grow) Host.MinHeight = need;
        ProfileScroller.Height = before;
        if (step is null && Math.Abs(after - before) < 0.5) { Finish(); return; }
        if (grow) LayoutChanged?.Invoke();
        step?.Invoke(0, before);

        var started = DateTime.UtcNow;
        _groupStep = (_, _) =>
        {
            var t = Math.Min(1, (DateTime.UtcNow - started).TotalMilliseconds / Motion.Ms(200));
            var eased = 1 - Math.Pow(1 - t, 3);
            var height = before + (after - before) * eased;
            ProfileScroller.Height = height;
            step?.Invoke(eased, height);
            if (t < 1) return;
            Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= _groupStep;
            _groupStep = null;
            // Figures that landed on the way are eased to in turn, not snapped to.
            if (_changedMidEase && _queuedGroup is null && AtRest?.Invoke() == true)
            {
                _changedMidEase = false;
                OldList.Source = null;
                OldList.Clip = null;
                EaseList(after, null);
                return;
            }
            Finish();
        };
        Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += _groupStep;

        void Finish()
        {
            _changedMidEase = false;
            ProfileScroller.Height = double.NaN;
            ProfileScroller.MaxHeight = cap;
            OldList.Source = null;
            OldList.Clip = null;
            // Always refit at the end, so a height measured wrong at the start cannot leave the window wrong.
            _regrouping = false;
            LayoutChanged?.Invoke();
            if (_queuedGroup is { } next)
            {
                _queuedGroup = null;
                Group_Click(next ? ByAccount : ByClaude, new RoutedEventArgs());
            }
        }
    }
    private bool _regrouping;
    private bool? _queuedGroup;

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
        for (var i = 0; i < Listed.Count; i++) Listed[i].ShowFlyoutRule(false);
        var anyAlone = false;
        var cards = saved.Select(a =>
        {
            var name = a.Title(saved);
            var icon = MainPage.PresetIcon(MainPage.PresetOf(a.Id, saved));
            var card = _standalone.FirstOrDefault(c => c.Key == a.Id && c.Name == name && ReferenceEquals(c.Icon, icon))
                ?? new FlyoutStandalone(a.Id, name, icon);
            card.AccountKey = AccountKeyOf(a);
            var alone = represented.Add(keys[a.Id]);
            anyAlone |= alone;
            ShowStandalone(card, sweep: alone);
            card.SetShown(alone);
            return card;
        }).ToList();
        if (!_standalone.SequenceEqual(cards))
        {
            _standalone.Clear();
            foreach (var card in cards) _standalone.Add(card);
        }
        if (anyAlone) ProfileScroller.Visibility = Visibility.Visible;
        NoProfiles.Visibility = ProfileScroller.Visibility == Visibility.Visible && Listed.Count == 0 && !anyAlone
            ? Visibility.Visible : Visibility.Collapsed;

        FlyoutAccount Describe(string key)
        {
            var profile = profiles.GetValueOrDefault(key);
            var name = profile?.Name ?? saved.First(a => a.Id == key).Title(saved);
            var usage = profile is null ? null : UsageMonitor.Peek(profile.ProfileDir)?.Usage;
            var limits = App.SharingResult?.Status?.Members.FirstOrDefault(m => m.Id == key)?.Limits;
            if (profile is null) limits ??= App.Sharing.PollOf(key).Limits ?? Saved(AccountKeyOf(saved.First(a => a.Id == key)));
            var figures = UsageStatus.LenderFigures(usage, limits, DateTimeOffset.UtcNow);
            return new(name, MainPage.PresetIcon(MainPage.PresetOf(key, saved)), figures);
        }
    }

    private static string AccountKeyOf(PoolAccount account) =>
        PoolMember.KeyFor(account.Id, account.AccountUuid, account.OrganizationUuid);

    // The relay and the first read both take a moment after a start.
    private static PoolLimits? Saved(string accountKey) => App.Sharing.History.Get(accountKey).CurrentLimits(DateTimeOffset.UtcNow);

    /// The relay's figure and the endpoint's are the same account's; the newer stands.
    private static void ShowStandalone(FlyoutStandalone card, bool sweep)
    {
        var member = App.SharingResult?.Status?.Members.FirstOrDefault(m => m.Id == card.Key);
        var poll = App.Sharing.PollOf(card.Key);
        var limits = member?.Limits is { } relayed && (poll.Limits is null || relayed.Observed >= poll.Limits.Observed) ? relayed : poll.Limits;
        limits ??= Saved(card.AccountKey);
        var usable = App.SharingResult?.Lending.GetValueOrDefault(card.Key) is not (SharedUsage.Lending.Unreadable or SharedUsage.Lending.Expired);
        card.Show(limits, poll, usable, member is { TokenRefused: false }, sweep);
    }

    private void ShowStandaloneQuietly()
    {
        foreach (var card in _standalone) ShowStandalone(card, sweep: false);
    }
}
