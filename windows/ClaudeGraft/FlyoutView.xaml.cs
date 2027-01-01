using System.Collections.ObjectModel;
using System.Linq;
using System.Threading.Tasks;
using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

/// The tray flyout's content: each profile as a compact card with its usage,
/// and the actions that used to live in the right-click menu. It raises the
/// window-level ones — showing the manager, quitting — rather than reaching for
/// the app itself, and dismisses the flyout once a card's Open is pressed.
public sealed partial class FlyoutView : UserControl
{
    public ObservableCollection<ShortcutRow> Rows { get; } = new();

    /// Raised for the actions the host window owns; the flyout only knows it
    /// wants them, not how the app carries them out.
    public event Action? OpenManagerRequested;
    public event Action? QuitRequested;
    public event Action? DonateRequested;
    public event Action? DismissRequested;

    /// The content changed size — a row added, an account's bars arriving — so
    /// the host window should measure again and refit. The view is stretched to
    /// the window, so its own SizeChanged cannot see the overflow; this says so.
    public event Action? LayoutChanged;

    private Updater.Release? _update;
    private readonly DispatcherTimer _clock = new() { Interval = TimeSpan.FromSeconds(1) };
    private int _clockTicks;
    private bool _refreshing;
    // Rows are rebuilt on every open and every open reads afresh, so a sweep on
    // each new reading swept every time. Only numbers that moved sweep now.
    private readonly Dictionary<string, (int, int, int?)> _shown = new(StringComparer.OrdinalIgnoreCase);

    private static (int, int, int?) Figures(UsageEntry entry) =>
        (entry.Usage?.FiveHour ?? -1, entry.Usage?.Week ?? -1, entry.Usage?.Fable);

    /// Whether this entry's numbers differ from the ones last on screen for the
    /// profile, remembering these as the ones on screen now.
    private bool Moved(string profile, UsageEntry entry)
    {
        var key = Path.GetFullPath(profile);
        var moved = !_shown.TryGetValue(key, out var last) || last != Figures(entry);
        _shown[key] = Figures(entry);
        return moved;
    }

    public FlyoutView()
    {
        InitializeComponent();
        DrawPanelEdges();
        ClipMaterial();
        Body.SizeChanged += (_, _) => FollowBody();
        WatchSwipe();
        App.UpdateProgressChanged += ReflectUpdate;
        Setup.RecheckRequested += Reload;
        Staging.Changed += Reload;
        Setup.Acted += () => DismissRequested?.Invoke();
        UsageMonitor.FetchingChanged += (profile, fetching) => DispatcherQueue.TryEnqueue(() =>
        {
            Reshape(() =>
            {
                foreach (var row in Rows.Where(r => Fs.SamePath(r.ProfileDir, profile)))
                    row.SetFetching(fetching);
            });
            UpdateRefreshButton();
        });
        _clock.Tick += (_, _) =>
        {
            if (++_clockTicks % 5 == 0)
                foreach (var row in Rows) row.Tick();
            UpdateRefreshButton();
        };
        _clock.Start();
        App.FlyoutLayoutChanged += () => DispatcherQueue.TryEnqueue(() =>
        {
            foreach (var row in Rows) row.LayoutSettingChanged();
            foreach (var card in _standalone) card.LayoutSettingChanged();
            ShowChats();
            LayoutChanged?.Invoke();
        });
        App.SharingChanged += () => { ShowChats(); Reshape(() => { if (OpenForUsage) UpdateGroups(); else ShowStandaloneQuietly(); }); };
        App.RecoveredChanged += () => { ShowRecovered(); LayoutChanged?.Invoke(); };
        // Rows fill in after they are added (titles, pickers); the popup grows in the same pass rather than scrolling.
        DirectList.SizeChanged += (_, e) => { if (_direct && e.NewSize.Height > e.PreviousSize.Height + 0.5) LayoutChanged?.Invoke(); };
        ChatOnScreen.Changed += ShowChats;
    }

    /// The panel's material, from the settings; None, or a machine that cannot render one, gets the
    /// opaque fill.
    public void SetMaterial(Func<Microsoft.UI.Xaml.Media.SystemBackdrop?> make)
    {
        _material = make;
        var material = make();
        var swap = ++_materialSwap;
        OpaqueSurface.Visibility = material is null ? Visibility.Visible : Visibility.Collapsed;
        // A backdrop replaced while still connected is called back for a target it has lost, and throws;
        // the old one is let go first and the new one attached once it has disconnected.
        MaterialSurface.SystemBackdrop = null;
        if (material is null) return;
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            if (swap == _materialSwap) MaterialSurface.SystemBackdrop = material;
        });
    }
    private int _materialSwap;
    private Func<Microsoft.UI.Xaml.Media.SystemBackdrop?>? _material;

    /// Detaching the material needs XAML still running, so it happens before exit, not on close.
    public void ReleaseMaterial()
    {
        _material = null;
        _materialSwap++;
        MaterialSurface.SystemBackdrop = null;
    }

    private void ClipMaterial()
    {
        var visual = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(MaterialClip);
        var shape = visual.Compositor.CreateRoundedRectangleGeometry();
        shape.CornerRadius = new System.Numerics.Vector2(8, 8);
        visual.Clip = visual.Compositor.CreateGeometricClip(shape);
        MaterialClip.SizeChanged += (_, e) => shape.Size = new System.Numerics.Vector2((float)e.NewSize.Width, (float)e.NewSize.Height);
    }

    /// Rebuilds the list and refreshes usage. Called each time the flyout opens,
    /// but not as a press: the endpoint rate-limits hard, and someone who opens
    /// the tray often was earning a refusal for every few opens. The five-minute
    /// cache answers an open; Refresh Usage is the way to ask.
    public void Reload()
    {
        App.Store.Load();
        var state = Onboarding.Check(App.Store);
        var ready = state == SetupState.Ready;
        Setup.Show(state);
        ProfileScroller.Visibility = ready ? Visibility.Visible : Visibility.Collapsed;
        RefreshButton.Visibility = ready ? Visibility.Visible : Visibility.Collapsed;
        var built = ready ? ProfileRows.Build() : new List<ShortcutRow>();
        var keep = ProfileRows.KeepShown(Rows, built);
        if (!keep) Rows.Clear();
        var rows = keep ? Rows.ToList() : built;
        foreach (var row in rows)
        {
            if (keep) row.SetSignedIn(Onboarding.IsSignedIn(row.ProfileDir));
            // A new row is built already holding its last figure, so its bars open
            // where they stand instead of filling up from zero while the read is out.
            else if (UsageMonitor.Peek(row.ProfileDir) is { } known)
                row.SetUsage(known, Moved(row.ProfileDir, known));
            if (!keep) Rows.Add(row);
            _ = LoadUsage(row);
        }
        UpdateGroups();
        ReflectUpdate();
        ShowChats();
        ShowRecovered();
        LayoutChanged?.Invoke();
        _ = MarkRunning(rows);
    }

    private void ShowRecovered()
    {
        var text = RecoveredNotice.Text(App.Recovered);
        RecoveredLine.Text = text ?? "";
        RecoveredLine.Visibility = text is null ? Visibility.Collapsed : Visibility.Visible;
    }

    // MARK: - Conversations

    private bool _othersShown;

    private static string KeyOf(string? profile)
    {
        if (profile is null) return "";
        if (Fs.SamePath(profile, GraftPaths.DefaultProfile)) return UsageSharing.MainKey;
        return App.Store.Shortcuts.FirstOrDefault(s => Fs.SamePath(s.ProfileDir, profile))?.Id.ToString() ?? "";
    }

    private static string NameOf(string key) => App.SharingName(key);

    /// The conversation on screen in the Claude in front comes first and alone;
    /// the rest wait behind a line saying how many, so they never push the
    /// figures off a short screen.
    private SharedChats.Source _conversationSource;

    public void SetConversationView(bool direct)
    {
        _direct = direct;
        Host.MinHeight = HeldHeight;
        Place(_dayShown);
        DirectScroller.Visibility = direct ? Visibility.Visible : Visibility.Collapsed;
        UsagePanel.Visibility = direct ? Visibility.Collapsed : Visibility.Visible;
        if (direct) PopulateConversations(DirectList, withNext: true);
        else DirectList.Children.Clear();
    }


    /// The panel's shadow is a composition drop shadow shaped by the rounded rectangle under the panel; the
    /// XAML shadow draws nothing on a clear window.
    private void DrawPanelEdges()
    {
        Microsoft.UI.Composition.SpriteVisual? sprite = null;
        ShadowHost.SizeChanged += (_, e) =>
        {
            if (sprite is null)
            {
                var compositor = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(ShadowHost).Compositor;
                var shadow = compositor.CreateDropShadow();
                shadow.BlurRadius = 24;
                shadow.Opacity = 0.35f;
                shadow.Offset = new System.Numerics.Vector3(0, 4, 0);
                shadow.Color = Microsoft.UI.Colors.Black;
                shadow.Mask = ShadowHost.GetAlphaMask();
                sprite = compositor.CreateSpriteVisual();
                sprite.Shadow = shadow;
                Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.SetElementChildVisual(ShadowHost, sprite);
            }
            sprite.Size = new System.Numerics.Vector2((float)e.NewSize.Width, (float)e.NewSize.Height);
        };
    }

    public void HoldScrollBar(bool hold)
    {
        if (hold) DirectScroller.VerticalScrollBarVisibility = ScrollBarVisibility.Hidden;
        else DirectScroller.ClearValue(ScrollViewer.VerticalScrollBarVisibilityProperty);
    }

    /// A window hidden under the pointer never tells its buttons the pointer left, so they reopen lit.
    public void ResetPointerStates() => ResetPointerStates(this);

    private static void ResetPointerStates(DependencyObject parent)
    {
        for (var i = 0; i < Microsoft.UI.Xaml.Media.VisualTreeHelper.GetChildrenCount(parent); i++)
        {
            var child = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetChild(parent, i);
            if (child is Control { IsEnabled: true } control and (Button or DropDownButton or HyperlinkButton))
                VisualStateManager.GoToState(control, "Normal", false);
            ResetPointerStates(child);
        }
    }

    private bool _direct;    private double Spare => _direct ? 0 : Reserve;

    private bool _dayOpen;
    private EventHandler<object>? _dayStep;
    private double _dayShown;   // 0 closed, 1 open, between while moving

    /// The height the open list adds, in DIPs. The window is always this much taller than the closed
    /// flyout, so opening or closing never resizes it: only composition properties and the window's
    /// region move.
    public double Reserve { get; private set; }

    /// The clear margin around the panel that its shadow falls in, in DIPs; the XAML pads by the same.
    public const double ShadowMargin = 24;

    /// Whether the flyout hangs from the top of the screen, so the list grows downward.
    public bool TopAnchored
    {
        get => _topAnchored;
        set { if (_topAnchored == value) return; _topAnchored = value; Place(_dayShown); }
    }
    private bool _topAnchored;

    /// How much of the reserve is not yet open, in DIPs; what the window region leaves out.
    public double Hidden => Spare * (1 - _dayShown) + _groupSlack;

    /// How much shorter the body is than the window holds room for; the panel is cut short by this much.
    private double _groupSlack;

    /// The panel's edge follows the body as it resizes, in the same layout pass, so they never part.
    private void FollowBody(bool settle = false)
    {
        var room = Host.MinHeight - 2 * ShadowMargin;
        var slack = room > 0 ? Math.Max(0, room - Body.ActualHeight) : 0;
        // A rebuilt list is short for a pass or two while its rows are realised; a shrink that does not
        // last is that, and following it showed as the panel's top flickering.
        if (_measuring) return;
        // A regrouping eases the list down on purpose, frame by frame; held back, its shrink landed all at once.
        if (slack > _groupSlack + 0.5 && !IsMoving && !settle && _groupStep is null)
        {
            _shrink ??= DispatcherQueue.CreateTimer();
            _shrink.Interval = TimeSpan.FromMilliseconds(100);
            _shrink.IsRepeating = false;
            _shrink.Tick -= ShrinkSettled;
            _shrink.Tick += ShrinkSettled;
            _shrink.Start();
            return;
        }
        _shrink?.Stop();
        _groupSlack = slack;
        Place(_dayShown);
        RegionChanged?.Invoke();
    }

    /// Laid out inside the window the body's measure is capped at the window's height, which is what is
    /// being decided; measured without a cap it says what it needs.
    private double NaturalBodyHeight()
    {
        Body.Measure(new Windows.Foundation.Size(Body.ActualWidth, double.PositiveInfinity));
        return Body.DesiredSize.Height;
    }

    private double _groupingsHeight, _held;

    // The groupings' height belongs to the usage view; the conversations view has none to hold.
    private double HeldHeight => _held > 0 ? _held : (_direct ? 0 : _groupingsHeight);

    /// Keeps the view at least this tall, in DIPs, so the window it fills need not shrink while shown;
    /// 0 lets it go.
    public void HoldAt(double height)
    {
        _held = height;
        Host.MinHeight = HeldHeight;
        // Letting go settles at once; holding follows the body like any other change, transient states deferred.
        FollowBody(settle: height == 0);
    }

    /// What the body needs with nothing held, padding included, in DIPs.
    public double BodyNeed() => NaturalBodyHeight() + 2 * ShadowMargin;

    private Microsoft.UI.Dispatching.DispatcherQueueTimer? _shrink;
    private bool _measuring;

    private void ShrinkSettled(Microsoft.UI.Dispatching.DispatcherQueueTimer sender, object args)
    {
        var room = Host.MinHeight - 2 * ShadowMargin;
        _groupSlack = room > 0 ? Math.Max(0, room - Body.ActualHeight) : 0;
        Place(_dayShown);
        RegionChanged?.Invoke();
    }

    /// Holds the window at the taller of the two groupings, so switching between them never resizes it.
    /// Returns whether that height changed.
    public bool MeasureGroupings()
    {
        var was = Host.MinHeight;
        _measuring = true;
        if (GroupChoice.Visibility == Visibility.Visible && _groupStep is null)
        {
            Host.MinHeight = 0;
            Body.UpdateLayout();
            var tallest = NaturalBodyHeight();
            App.Settings.UsageByAccount = !App.Settings.UsageByAccount;
            UpdateGroups(placePill: false);
            // Rows nested in new rows are templated a pass later, so one pass measures them short.
            Body.UpdateLayout();
            Body.UpdateLayout();
            // Measured under its own cap: the other grouping's three Claudes are not this one's.
            FitTo(_fitHeight, regrouping: true);
            Body.UpdateLayout();
            tallest = Math.Max(tallest, NaturalBodyHeight());
            App.Settings.UsageByAccount = !App.Settings.UsageByAccount;
            UpdateGroups(placePill: false);
            Body.UpdateLayout();
            FitTo(_fitHeight, regrouping: true);
            _groupingsHeight = tallest + 2 * ShadowMargin;
            Host.MinHeight = HeldHeight;
            Body.UpdateLayout();
            Body.UpdateLayout();
        }
        else { _groupingsHeight = 0; Host.MinHeight = HeldHeight; }
        _measuring = false;
        FollowBody(settle: true);
        return Math.Abs(Host.MinHeight - was) > 0.5;
    }

    /// Whether the panel's height is animating.
    public bool IsMoving => _dayStep is not null || _groupStep is not null || _sourceStep is not null;

    /// The visible part of the window changed; it is for the window to cut its region to it.
    public event Action? RegionChanged;

    private void Conversations_Click(object sender, RoutedEventArgs e)
    {
        // Measured while hidden, the cards' dropdowns had no templates and the list came out a line short;
        // on screen now, it measures true before it opens.
        if (!_dayOpen && _dayStep is null && RemeasureDayList()) LayoutChanged?.Invoke();
        _dayOpen = !_dayOpen;
        ConversationsChevron.Glyph = _dayOpen ? "" : "";
        ConversationsWord.Text = _dayOpen ? L10n.Text("Hide") : L10n.Text("Show");
        if (_dayStep is not null) Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= _dayStep;
        _dayStep = null;
        if (_dayOpen)
        {
            App.Instance.SyncSharingSoon();
            SetDayListReachable(true);
        }
        var from = _dayShown;
        var to = _dayOpen ? 1.0 : 0.0;
        var started = DateTime.UtcNow;
        _dayStep = (_, _) =>
        {
            var t = Math.Min(1, (DateTime.UtcNow - started).TotalMilliseconds / Motion.Ms(200));
            _dayShown = from + (to - from) * (1 - Math.Pow(1 - t, 3));
            Place(_dayShown);
            RegionChanged?.Invoke();
            if (t < 1) return;
            Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= _dayStep;
            _dayStep = null;
            RegionChanged?.Invoke();
            if (!_dayOpen) SetDayListReachable(false);
        };
        Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += _dayStep;
    }

    private bool _translating;

    private void EnableTranslation()
    {
        if (_translating) return;
        _translating = true;
        Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.SetIsTranslationEnabled(UsagePanel, true);
        Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.SetIsTranslationEnabled(Footer, true);
        Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.SetIsTranslationEnabled(DirectScroller, true);
    }

    /// Everything above the list rides with the open part of the window, and the footer is held where it
    /// sits, so the list is revealed between them. Which way "with the window" points depends on the edge.
    private void Place(double shown)
    {
        EnableTranslation();
        var behind = 1 - shown;
        var above = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(UsagePanel);
        var foot = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(Footer);
        var panel = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(DayPanel);
        var hidden = (float)(Spare * behind);
        // The grouping's slack is room the content has given up, so from the bottom everything moves down by it.
        var slack = TopAnchored ? 0 : (float)_groupSlack;
        above.Properties.InsertVector3("Translation", new System.Numerics.Vector3(0, TopAnchored ? 0 : hidden + slack, 0));
        foot.Properties.InsertVector3("Translation", new System.Numerics.Vector3(0, -hidden, 0));
        Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(DirectScroller).Properties.InsertVector3("Translation", new System.Numerics.Vector3(0, slack, 0));
        panel.Opacity = (float)shown;
        var cut = hidden + _groupSlack;
        Frame.Margin = new Thickness(0, TopAnchored ? 0 : cut, 0, TopAnchored ? cut : 0);
        panel.Clip = hidden > 0 ? panel.Compositor.CreateInsetClip(0, 0, 0, hidden) : null;
    }

    /// A list at no visibility is still laid out, so opening it needs no build; keeping it out of focus and
    /// of the accessibility tree is what stands in for Collapsed.
    private void SetDayListReachable(bool reachable)
    {
        DayPanel.IsEnabled = reachable;
        AutomationProperties.SetAccessibilityView(DayPanel, reachable ? Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Content : Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
    }

    private static bool DayListShown => App.ConversationsInFlyout;

    private void KeepDayListBuilt()
    {
        if (!DayListShown)
        {
            _dayOpen = false;
            _dayShown = 0;
            ConversationsChevron.Glyph = "";
            ConversationsWord.Text = L10n.Text("Show");
            DayPanel.Height = 0;
            DayPanel.Margin = new Thickness(0, -2, 0, 0);
            DayList.Children.Clear();
            Reserve = 0;
            Place(0);
            return;
        }
        if (_dayOpen || _dayStep is not null) return;
        SetDayListReachable(false);
        PopulateConversations(DayList, withNext: false, sync: false);
        RemeasureDayList();
    }

    /// Fixes the list's height at what it lays out to. Its dropdown has no template until a real layout
    /// pass, and measured before that the list comes out about twice as tall, so the window calls this
    /// again once it is on screen. Returns whether the reserve changed.
    public bool RemeasureDayList()
    {
        if (!DayListShown || _dayStep is not null || _sourceStep is not null) return false;
        DayPanel.Margin = new Thickness(0);
        DayPanel.Height = double.NaN;
        DayPanel.UpdateLayout();
        var natural = DayPanel.ActualHeight;
        DayPanel.Height = natural;
        var reserve = natural + 2;   // the stack's spacing above the list
        var changed = Math.Abs(reserve - Reserve) > 0.5;
        Reserve = reserve;
        Place(_dayShown);
        return changed;
    }

    private EventHandler<object>? _sourceStep;
    private bool _switchingSource;

    /// The Claude view's switch, for the day list's source: a picture of the old rows fades out over the
    /// new ones fading in while the list's height eases between them, and the panel's edge follows.
    private async void SwitchSource(UIElement rows, Image ghost, Action show)
    {
        // A switch made mid-swap waits for it, as a regrouping does.
        if (_switchingSource) return;
        _switchingSource = true;
        var before = DayPanel.ActualHeight;
        var picture = new Microsoft.UI.Xaml.Media.Imaging.RenderTargetBitmap();
        var render = picture.RenderAsync(rows).AsTask();
        if (await Task.WhenAny(render, Task.Delay(150)) != render || render.IsFaulted) picture = null;
        ghost.Source = picture;
        ghost.Width = rows.ActualSize.X;
        ghost.Height = rows.ActualSize.Y;
        ghost.Opacity = 1;

        var shown = _conversationSource;
        show();
        DayPanel.Height = double.NaN;
        // New dropdowns are templated a pass later, and measured before that they come out wrong.
        DayPanel.UpdateLayout();
        DayPanel.UpdateLayout();
        var after = DayPanel.ActualHeight;
        DayPanel.Height = after;
        var need = NaturalBodyHeight() + 2 * ShadowMargin;
        var grow = need > Host.MinHeight + 0.5;
        if (grow) Host.MinHeight = need;
        DayPanel.Height = before;
        if (grow) LayoutChanged?.Invoke();
        var visual = Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(rows);
        visual.Opacity = 0;

        var started = DateTime.UtcNow;
        _sourceStep = (_, _) =>
        {
            var t = Math.Min(1, (DateTime.UtcNow - started).TotalMilliseconds / Motion.Ms(200));
            var eased = 1 - Math.Pow(1 - t, 3);
            visual.Opacity = (float)eased;
            ghost.Opacity = 1 - eased;
            DayPanel.Height = before + (after - before) * eased;
            if (t < 1) return;
            Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= _sourceStep;
            _sourceStep = null;
            ghost.Source = null;
            _switchingSource = false;
            // Always measured again at the end, so a height measured wrong at the start cannot stay.
            RemeasureDayList();
            LayoutChanged?.Invoke();
            if (_conversationSource != shown) SwitchSource(rows, ghost, show);
        };
        Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += _sourceStep;
    }

    // The next-conversation rows already sit in the flyout's own section, so only the direct view repeats them.
    private void PopulateConversations(StackPanel list, bool withNext, bool sync = true)
    {
        if (sync) App.Instance.SyncSharingSoon();
        list.Children.Clear();
        var sharing = UsageSharing.Load();
        var chats = SharedChats.Build(App.SharingResult?.Status, sharing, ChatOnScreen.RecordFor, null, null, ChatOnScreen.ExternalRecord);
        var now = DateTimeOffset.UtcNow;
        var sources = new List<string> { L10n.Text("All"), L10n.Text("Desktop"), L10n.Text("CLI") };
        if (SharedChats.Recent(chats, SharedChats.Source.Pi, now).Count > 0 ||
            sharing.Lenders.GetValueOrDefault(UsageSharing.PiKey) is { Count: > 0 })
            sources.Add(L10n.Text("Pi"));
        if ((int)_conversationSource >= sources.Count) _conversationSource = SharedChats.Source.All;
        var picker = new Grid { ColumnSpacing = 4 };
        AutomationProperties.SetName(picker, L10n.Text("Conversations"));
        AutomationProperties.SetAutomationId(picker, "conversations.source");
        // The direct view and the flyout each hold a list at once; a shared group name would join their choices.
        var group = "conversations.source." + list.Name;
        // A background, so a picture of the rows takes their whole box: without one it was cut to the
        // centred line of an empty list, then stretched across the width.
        var rows = new StackPanel { Spacing = 4, Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        // Holds a picture of the rows as they were while the new ones fade in over it; takes no room.
        var ghostHolder = new Canvas { Height = 0, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false };
        AutomationProperties.SetAccessibilityView(ghostHolder, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        var ghost = new Image { Stretch = Microsoft.UI.Xaml.Media.Stretch.Fill, Opacity = 0 };
        ghostHolder.Children.Add(ghost);
        for (var i = 0; i < sources.Count; i++)
        {
            picker.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var source = (SharedChats.Source)i;
            var choice = new RadioButton
            {
                Content = sources[i], GroupName = group, IsChecked = source == _conversationSource,
                Style = (Style)Resources["SourceChoice"],
            };
            AutomationProperties.SetAutomationId(choice, $"conversations.source.{source.ToString().ToLowerInvariant()}");
            choice.Checked += (_, _) =>
            {
                if (_conversationSource == source) return;
                _conversationSource = source;
                if (list == DayList) SwitchSource(rows, ghost, ShowSource);
                else Refresh();
            };
            Grid.SetColumn(choice, i);
            picker.Children.Add(choice);
        }
        list.Children.Add(picker);
        var stage = new Grid();
        stage.Children.Add(rows);
        stage.Children.Add(ghostHolder);
        list.Children.Add(stage);
        void ShowSource()
        {
            rows.Children.Clear();
            var currentSharing = UsageSharing.Load();
            if (withNext) AddNextChoices(rows, currentSharing, _conversationSource);
            var current = SharedChats.Build(App.SharingResult?.Status, currentSharing, ChatOnScreen.RecordFor,
                null, null, ChatOnScreen.ExternalRecord);
            var recent = SharedChats.Recent(current, _conversationSource, DateTimeOffset.UtcNow);
            foreach (var chat in recent)
                rows.Children.Add(ChatRow(chat, showClaude: true, emphasised: false));
            if (recent.Count == 0)
                rows.Children.Add(new TextBlock
                {
                    Text = L10n.Text("No conversations in the last day"), Margin = new Thickness(0, 4, 0, 0),
                    HorizontalAlignment = HorizontalAlignment.Center, Style = (Style)Resources["Under"],
                });
        }
        // Conversations arrive after launch while the list is on screen; the window must grow with them, not at the next refresh.
        // The day list's height is fixed at what it held when measured, so new rows need it measured again.
        void Refresh()
        {
            ShowSource();
            if (list == DayList) RemeasureDayList();
            LayoutChanged?.Invoke();
        }
        rows.Loaded += (_, _) => { App.SharingChanged += Refresh; ChatOnScreen.Changed += Refresh; };
        rows.Unloaded += (_, _) => { App.SharingChanged -= Refresh; ChatOnScreen.Changed -= Refresh; };
        ShowSource();
    }

    /// The Mac's borderless menu: only the value shows, and the row it sits in says what it is for.
    private static DropDownButton QuietDropDown(string value, MenuFlyout menu) => new()
    {
        Content = value, Flyout = menu, FontSize = 12, VerticalAlignment = VerticalAlignment.Center,
        Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent),
        BorderBrush = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent),
        Padding = new Thickness(8, 3, 8, 3), MinHeight = 0, CornerRadius = new CornerRadius(5),
    };

    private static void AddNextChoices(StackPanel target, UsageSharing sharing, SharedChats.Source source)
    {
        foreach (var sender in sharing.Lenders.Keys)
        {
            var choices = sharing.Choices(sender);
            if (choices.Count < 2 || !SharedChats.Includes(source, sender)) continue;
            var waiting = App.SharingResult?.Status?.Next.FirstOrDefault(n => n.Sender == sender && n.Until > DateTimeOffset.Now);
            var menu = new MenuFlyout();
            // Marked as it opens, from the choice as it stands then: a radio item set before it is in a
            // menu loses its check, and the choice can change elsewhere after the menu is built.
            menu.Opening += (_, _) =>
            {
                var chosen = App.SharingResult?.Status?.Next.FirstOrDefault(n => n.Sender == sender && n.Until > DateTimeOffset.Now)?.Account;
                foreach (var item in menu.Items.OfType<ToggleMenuFlyoutItem>()) item.IsChecked = Equals(item.Tag, chosen);
            };
            void Choice(string label, string? account)
            {
                var item = new ToggleMenuFlyoutItem { Text = label, Tag = account };
                item.Click += async (_, _) => await App.ChooseNext(sender, account);
                menu.Items.Add(item);
            }
            Choice(L10n.Text("Automatic"), null);
            foreach (var key in choices) Choice(NameOf(key), key);
            // Inset as a conversation's card is, so the icons stand in one column.
            var row = new Grid { ColumnSpacing = 10, Padding = new Thickness(10, 0, 0, 0) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var asked = L10n.Format("Next conversation in {0}", NameOf(sender));
            var shown = L10n.Format("Next in {0}", NameOf(sender));
            row.Children.Add(SenderIcon(sender));
            var words = new TextBlock { Text = shown, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
            ToolTipService.SetToolTip(words, asked);
            Grid.SetColumn(words, 1);
            row.Children.Add(words);
            var button = QuietDropDown(waiting == null ? L10n.Text("Automatic") : NameOf(waiting.Account), menu);
            Grid.SetColumn(button, 2);
            row.Children.Add(button);
            AutomationProperties.SetName(button, asked);
            AutomationProperties.SetItemStatus(button, waiting == null ? L10n.Text("Automatic") : NameOf(waiting.Account));
            AutomationProperties.SetAutomationId(button, "flyout.next." + sender);
            target.Children.Add(row);
        }
    }

    private void ShowChats()
    {
        var front = FrontClaude.Profile;
        var frontKey = KeyOf(front);
        var chats = SharedChats.Build(App.SharingResult?.Status, UsageSharing.Load(), ChatOnScreen.RecordFor,
            frontKey, front is null ? null : ChatOnScreen.OnScreenSession(front), ChatOnScreen.ExternalRecord);
        ChatList.Children.Clear();
        ConversationsButton.Visibility = DayListShown ? Visibility.Visible : Visibility.Collapsed;
        KeepDayListBuilt();
        // Conversations asked for in the tray live there with their next-conversation choices; the flyout
        // then has no section for them.
        var inFlyout = App.ConversationsInFlyout;
        if (inFlyout) AddNextChoices(ChatList, UsageSharing.Load(), SharedChats.Source.All);
        Conversations.Visibility = inFlyout ? Visibility.Visible : Visibility.Collapsed;
        // In the flyout they are the expandable day list, not rows here.
        if (chats.Count == 0 || !inFlyout || DayListShown) return;
        var inFront = chats[0].Claude == frontKey ? chats[0] : null;
        var others = chats.Where(c => c != inFront).Take(8).ToList();
        var showClaude = chats.Select(c => c.Claude).Distinct().Count() > 1;
        if (inFront is not null)
        {
            ChatList.Children.Add(ChatRow(inFront, showClaude: false, emphasised: true));
            if (others.Count > 0)
            {
                var toggle = new HyperlinkButton
                {
                    Content = _othersShown ? L10n.Format("Hide other conversations · {0}", others.Count) : L10n.Format("Show other conversations · {0}", others.Count),
                    Padding = new Thickness(0),
                    FontSize = 12,
                };
                AutomationProperties.SetAutomationId(toggle, "flyout.conversations.others");
                toggle.Click += (_, _) =>
                {
                    _othersShown = !_othersShown;
                    ShowChats();
                    LayoutChanged?.Invoke();
                };
                ChatList.Children.Add(toggle);
            }
        }
        if (inFront is null || _othersShown)
            foreach (var chat in others) ChatList.Children.Add(ChatRow(chat, showClaude, emphasised: false));
    }

    private UIElement ChatRow(SharedChats.Chat chat, bool showClaude, bool emphasised)
    {
        var title = string.IsNullOrWhiteSpace(chat.Title) ? L10n.Text("Untitled conversation") : chat.Title!;
        // The title has the card's whole width to itself; what it is in and who answers share the line under it.
        var card = new Grid
        {
            ColumnSpacing = 10, Padding = new Thickness(10, 6, 6, 4), CornerRadius = new CornerRadius(6),
            Background = Themed.Brush("SubtleFillColorSecondaryBrush"),
        };
        card.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        card.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        card.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        card.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var icon = SenderIcon(chat.Claude);
        icon.VerticalAlignment = VerticalAlignment.Center;
        card.Children.Add(icon);

        var heading = new TextBlock
        {
            Text = title, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 0, 10, 0),
            FontWeight = emphasised ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
        };
        ToolTipService.SetToolTip(heading, title);
        Grid.SetColumn(heading, 1);
        card.Children.Add(heading);

        var line = new Grid { ColumnSpacing = 4 };
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var ago = UsageStatus.Ago(chat.LastAt, DateTimeOffset.UtcNow);
        var detail = chat.PassedOver && chat.Assigned is string a ? L10n.Format("{0} had no room", NameOf(a))
            : showClaude ? $"{NameOf(chat.Claude)} · {ago}" : ago;
        line.Children.Add(new TextBlock
        {
            Text = detail, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
            Foreground = Themed.Brush(chat.PassedOver ? "SystemFillColorCautionBrush" : "TextFillColorSecondaryBrush"),
        });
        Grid.SetRow(line, 1);
        Grid.SetColumn(line, 1);
        card.Children.Add(line);

        var answering = SharedChats.AnsweringKey(chat);
        var label = answering is null ? L10n.Text("Automatic") : chat.Assigned is null ? L10n.Format("Auto · {0}", NameOf(answering)) : NameOf(answering);
        var menu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight };
        void Add(string text, string? to)
        {
            var item = new RadioMenuFlyoutItem { Text = text, GroupName = "account." + chat.Id, IsChecked = chat.Assigned == to };
            item.Click += (_, _) => Assign(chat.Id, to);
            menu.Items.Add(item);
        }
        Add(chat.ServedBy is string served && chat.Assigned is null ? L10n.Format("Automatic · now {0}", NameOf(served)) : L10n.Text("Automatic"), null);
        foreach (var choice in chat.Choices) Add(NameOf(choice), choice);
        var button = QuietDropDown(label, menu);
        // Several reading "Claude 2" would not say which conversation each moves.
        AutomationProperties.SetName(button, L10n.Format("Account answering “{0}”", title));
        AutomationProperties.SetAutomationId(button, $"flyout.conversation.{chat.Id}.account");
        ToolTipService.SetToolTip(button, L10n.Text("Which account answers this conversation"));
        button.Padding = new Thickness(8, 2, 8, 2);
        Grid.SetColumn(button, 1);
        line.Children.Add(button);
        return card;
    }

    /// The Claude a conversation is in, by the icon it wears in the list above; the command line and
    /// outside senders have no Claude icon of their own.
    private static FrameworkElement SenderIcon(string key)
    {
        FrameworkElement icon = key == UsageSharing.CliKey ? new FontIcon { Glyph = "", FontSize = 14 }
            : key == UsageSharing.PiKey || UsageSharing.IsExternal(key) ? new FontIcon { Glyph = "", FontSize = 14 }
            : new Image { Source = MainPage.PresetIcon(MainPage.PresetOf(key, PoolAccounts.Load())) };
        icon.Width = icon.Height = 17;
        icon.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetAccessibilityView(icon, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        return icon;
    }

    private void Assign(string session, string? to)
    {
        try { SharedChats.Assign(UsageSharing.Read(), session, to, DateTimeOffset.UtcNow).Save(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Text.Json.JsonException) { return; }
        ShowChats();
        App.Instance.SyncSharingSoon();
    }

    private bool _checking;

    private void ReflectUpdate()
    {
        _update = App.AvailableUpdate;
        var downloading = App.UpdateDownload;
        GraftWords.Inlines.Clear();
        GraftWords.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = "Claude Graft", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        GraftWords.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
        {
            Text = " " + (_update is null
                ? _checking ? L10n.Format("{0} · checking", Updater.Shown)
                    : App.UpdateChecked ? L10n.Format("{0} · Up to date", Updater.Shown) : Updater.Shown
                : downloading is { } f
                    ? L10n.Format("{0} · downloading {1}%", _update.Version, (int)Math.Round(f * 100))
                    : L10n.Format("{0} is available · you have {1}", _update.Version, Updater.Shown)),
            Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
        });
        GraftGlyph.Glyph = _update is not null ? "" : _checking || !App.UpdateChecked ? "" : "";
        var busy = _checking || downloading is not null;
        GraftCheckBusy.IsActive = busy;
        GraftCheckBusy.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        CheckButton.Visibility = busy || _update is not null ? Visibility.Collapsed : Visibility.Visible;
        AvailableButton.Visibility = _update is not null && downloading is null ? Visibility.Visible : Visibility.Collapsed;
        var showBar = downloading is not null && _update is not null;
        if (showBar) UpdateProgress.Value = downloading!.Value;
        if ((UpdateProgress.Visibility == Visibility.Visible) != showBar)
        {
            UpdateProgress.Visibility = showBar ? Visibility.Visible : Visibility.Collapsed;
            LayoutChanged?.Invoke();
        }
    }

    private async void Check_Click(object sender, RoutedEventArgs e)
    {
        _checking = true;
        ReflectUpdate();
        // Long enough to be seen, since an unchanged answer otherwise looks like nothing happened.
        var shown = Task.Delay(800);
        // A failed check is left silent, the way the Mac's is; the reason is in diagnostics.
        try { await App.Instance.RunUpdateCheckAsync(); }
        catch { }
        await shown;
        _checking = false;
        ReflectUpdate();
    }

    /// The flyout stays up so the download can be watched; the progress itself
    /// arrives through ReflectUpdate, and a failure puts the offer back.
    private async void Install_Click(object sender, RoutedEventArgs e)
    {
        if (_update is null) return;
        await App.Instance.InstallUpdateAsync(_update);
    }

    /// The dots come in after the window is up, not before it: reading which
    /// Claude is running is a WMI query, slow enough that doing it inline made
    /// the flyout crawl open. It runs off the UI thread and lights the dots when
    /// it lands — a beat late is not something the eye catches on a status dot.
    private async Task MarkRunning(IReadOnlyList<ShortcutRow> rows)
    {
        IReadOnlyList<(int pid, string command)> processes;
        try { processes = await Task.Run(ClaudeProcesses.Enumerate); }
        catch (IOException) { return; }
        foreach (var row in rows)
            if (Rows.Contains(row)) row.SetRunning(Staging.For(row.ProfileDir)?.Running == true || ClaudeProcesses.IsRunning(row.ProfileDir, processes));
    }

    private async Task LoadUsage(ShortcutRow row) => await LoadUsage(row, interactive: false);

    private async Task LoadUsage(ShortcutRow row, bool interactive)
    {
        var entry = await ProfileRows.ReadUsageSafe(row.ProfileDir, interactive);
        // Back on the UI thread after the await; the row may have been cleared
        // by a reload since.
        if (!Rows.Contains(row)) return;
        if (entry is not null)
        {
            // The bars may just have appeared, which makes the flyout taller.
            Reshape(() => row.SetUsage(entry, Moved(row.ProfileDir, entry)));
        }
        else
        {
            // No reading at all: un-gate Start Session rather than leaving it
            // held on a usage figure that never comes.
            row.MarkUsageUnavailable();
        }
    }

    private void Open_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: ShortcutRow row })
        {
            row.RecheckLinkHandler();
            _ = App.OpenFromTray(row);
            DismissRequested?.Invoke();
        }
    }


    /// Opens a five-hour window on one account by sending it a single short
    /// message, the way the Mac dropdown's per-row Start Session does. Only a
    /// press reaches here; the button gives way to a spinner while it runs and a
    /// second press is refused, so a window that is already opening is not asked
    /// for twice.
    private async void Start_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement { Tag: ShortcutRow row } || row.Starting) return;
        row.Problem = null;
        row.Starting = true;
        var profile = row.ProfileDir;

        var problem = await Task.Run(() => SessionStarter.StartAsync(profile));

        // The window this just opened is exactly what the stored reading predates,
        // so it is dropped rather than waited out, then the row's usage re-read.
        UsageMonitor.Invalidate(profile);
        row.Starting = false;
        row.Problem = problem;
        if (Rows.Contains(row)) await LoadUsage(row);
        LayoutChanged?.Invoke();
    }

    /// Re-reads every account's usage from the endpoint, skipping the cache and
    /// the backoff the way the Mac's Refresh Usage does — a figure someone is
    /// looking at and pressed for.
    private async void Refresh_Click(object sender, RoutedEventArgs e)
    {
        _refreshing = true;
        UpdateRefreshButton();
        try
        {
            var rows = Rows.ToList();
            await Task.WhenAll(rows.Select(row => LoadUsage(row, interactive: true)).Append(App.Sharing.RefreshAccountsAsync()));
            await MarkRunning(rows);
            App.Instance.SyncSharingSoon();
        }
        finally
        {
            _refreshing = false;
            UpdateRefreshButton();
        }
    }

    private void UpdateRefreshButton()
    {
        var state = UsageStatus.RefreshButton(
            _refreshing || Rows.Any(r => r.Fetching), ProfileRows.HeldUntil(Rows), DateTimeOffset.UtcNow);
        RefreshButton.Content = state.Text;
        RefreshButton.IsEnabled = state.Enabled;
    }

    private void Manager_Click(object sender, RoutedEventArgs e)
    {
        OpenManagerRequested?.Invoke();
        DismissRequested?.Invoke();
    }

    private void Quit_Click(object sender, RoutedEventArgs e) => QuitRequested?.Invoke();

    private const int RowsBeforeScrolling = 3;
    private double _fitHeight = double.PositiveInfinity;

    /// Shows up to three Claudes in full before the list scrolls, and never runs the flyout off the screen.
    public void FitTo(double height) => FitTo(height, regrouping: false);

    private void FitTo(double height, bool regrouping)
    {
        _fitHeight = height;
        // A regrouping eases the list's height itself and refits when it ends; capped now, it snapped short.
        if (_regrouping && !regrouping) return;
        if (DirectScroller.Visibility == Visibility.Visible)
        {
            DirectScroller.MaxHeight = Math.Max(1, height - 2);
            return;
        }
        ProfileScroller.MaxHeight = double.PositiveInfinity;
        Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        var cap = double.PositiveInfinity;
        if (Listed.Count > RowsBeforeScrolling)
        {
            cap = 0;
            for (var i = 0; i < RowsBeforeScrolling; i++)
                if (ProfileList.ContainerFromIndex(i) is UIElement row) cap += row.DesiredSize.Height;
            if (cap <= 0) cap = double.PositiveInfinity;
        }
        var overflow = DesiredSize.Height - Math.Max(0, ProfileScroller.DesiredSize.Height - cap) - height;
        if (overflow > 0) cap = Math.Min(cap, ProfileScroller.DesiredSize.Height - overflow);
        ProfileScroller.MaxHeight = Math.Max(120, cap);
    }

    private void Donate_Click(object sender, RoutedEventArgs e)
    {
        DonateRequested?.Invoke();
        DismissRequested?.Invoke();
    }

    private void ClaudeRestart_Requested()
    {
        DismissRequested?.Invoke();
        App.ConfirmRestartClaudes();
    }
}
