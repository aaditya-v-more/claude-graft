using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;

namespace ClaudeGraft;

/// <summary>
/// The app's preferences as a page of their own, each applied the moment it changes,
/// as Windows 11's are. Auto-start is read from and written to the Startup folder
/// rather than the settings file, so the switch shows the real state.
/// </summary>
public sealed partial class SettingsPage : Page
{
    private static string AboutLine => L10n.Text("Keeps reporting usage from the tray icon after its window is closed; quit it from there");
    private bool _loading;
    private Updater.Release? _update;

    public SettingsPage()
    {
        InitializeComponent();
        NavigationCacheMode = NavigationCacheMode.Required;
        AboutCard.Header = $"Claude Graft {Updater.Shown}";
        AboutCard.GlyphTapped += CountTowardDebug;
        foreach (var (card, panel) in Categories) card.Click += () => ShowCategory(card, panel);
        TaskbarStripCard.RegisterPropertyChangedCallback(SettingsCard.IsExpandedProperty,
            (_, _) => ExpanderReveal.Set(TaskbarOptions, TaskbarStripCard.IsExpanded, TaskbarPanel, TaskbarStripGroup));
        SectionScroll.SizeChanged += (_, e) => FitTaskbarCards(e.NewSize.Height);
        Loaded += (_, _) => App.UpdateProgressChanged += ReflectDownload;
        Unloaded += (_, _) => App.UpdateProgressChanged -= ReflectDownload;
    }

    private UIElement? _shown;

    // Leave room for the chime switch when both strip options are showing.
    private void FitTaskbarCards(double height)
    {
        var compact = height < 560;
        foreach (var card in TaskbarPanel.Children.OfType<SettingsCard>().Prepend(TaskbarStripCard))
        {
            if (compact)
            {
                card.Padding = new Thickness(16, 4, 16, 4);
                card.MinHeight = 52;
            }
            else
            {
                card.ClearValue(Control.PaddingProperty);
                card.ClearValue(FrameworkElement.MinHeightProperty);
            }
        }
        foreach (var option in TaskbarOptions.Children.OfType<Grid>()) option.MinHeight = compact ? 32 : 48;
    }

    private Dictionary<SettingsCard, StackPanel> Categories => _categories ??= new()
    {
        [AppearanceCategory] = AppearancePanel, [StartupCategory] = StartupPanel, [TaskbarCategory] = TaskbarPanel,
        [UpdatesCategory] = UpdatesPanel, [AboutCategory] = AboutPanel,
    };
    private Dictionary<SettingsCard, StackPanel>? _categories;

    /// Raised with the category now open, or null at the hub.
    public event Action<string?>? PlaceChanged;

    private void ShowCategory(SettingsCard card, StackPanel panel)
    {
        HubTitle.Visibility = Visibility.Collapsed;
        Breadcrumb.Visibility = Visibility.Visible;
        BreadcrumbCurrent.Text = card.Header;
        Show(panel, animate: true, forward: true);
        PlaceChanged?.Invoke(card.Name);
    }

    /// The hub, or the category a place in the window's history names.
    public void ShowPlace(string? category)
    {
        var (card, panel) = Categories.FirstOrDefault(c => c.Key.Name == category);
        if (card is null) ShowHub();
        else ShowCategory(card, panel);
    }

    /// The hub or one category's page, slid in from the side it was reached from.
    private void Show(UIElement layer, bool animate, bool forward)
    {
        foreach (var other in Layers.Children) other.Visibility = Visibility.Collapsed;
        layer.Visibility = Visibility.Visible;
        _shown = layer;
        SectionScroll.ChangeView(null, 0, null, disableAnimation: true);
        if (!animate) return;
        layer.OpacityTransition = null;
        layer.TranslationTransition = null;
        layer.Opacity = 0;
        layer.Translation = new System.Numerics.Vector3(forward ? 48 : -48, 0, 0);
        layer.OpacityTransition = new ScalarTransition();
        layer.TranslationTransition = new Vector3Transition();
        DispatcherQueue.TryEnqueue(() =>
        {
            layer.Opacity = 1;
            layer.Translation = default;
        });
    }

    /// Settings in the sidebar, the breadcrumb and a fresh visit all land here.
    public void ShowHub(bool animate = true)
    {
        var wasHub = ReferenceEquals(_shown, HubPanel);
        HubTitle.Visibility = Visibility.Visible;
        Breadcrumb.Visibility = Visibility.Collapsed;
        Show(HubPanel, animate && !wasHub, forward: false);
        PlaceChanged?.Invoke(null);
    }

    private void Breadcrumb_Click(object sender, RoutedEventArgs e) => ShowHub();

    // Read again on every visit: the tray, the main card and Windows itself change some of these.
    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        ShowHub(animate: false);
        _loading = true;
        var current = App.Settings;
        // The combo order matches the enum order, so the choice round-trips through the index.
        ThemeBox.SelectedIndex = (int)current.Theme;
        BackdropBox.SelectedIndex = (int)current.Backdrop;
        DrawPalettes();
        PaletteGrid.SelectedIndex = (int)current.Palette;
        AutoStartSwitch.IsOn = AutoStart.IsEnabled();
        StartHiddenSwitch.IsOn = current.StartHidden;
        HoldUpdatesSwitch.IsOn = current.HoldUpdates;
        TaskbarStripSwitch.IsOn = current.TaskbarStrip;
        ConversationsSwitch.IsOn = current.ShowConversations;
        FlyoutLayoutBox.SelectedIndex = (int)current.FlyoutLayout;
        FrontIconSwitch.IsChecked = current.FrontIcon;
        FrontNameSwitch.IsChecked = current.FrontName;
        BadgesSwitch.IsOn = current.TaskbarBadges;
        ChimeSwitch.IsOn = current.Chime;
        // Only an install Graft can update by hand can safely stop updating itself.
        ManualClaudeCard.Visibility = ClaudeDesktopUpdates.IsSquirrel ? Visibility.Visible : Visibility.Collapsed;
        try { ManualClaudeSwitch.IsOn = ManualUpdates.Enabled; ManualClaudeSwitch.IsEnabled = true; }
        catch (IOException) { ManualClaudeSwitch.IsEnabled = false; }
        _loading = false;
        ReflectUpdate();
        ReflectDownload();
    }

    private void Changed(object sender, object e)
    {
        if (_loading) return;
        var current = App.Settings;
        App.ApplySettings(new GraftSettings
        {
            Theme = (AppTheme)Math.Max(0, ThemeBox.SelectedIndex),
            Backdrop = (BackdropMaterial)Math.Max(0, BackdropBox.SelectedIndex),
            Palette = (AppPalette)Math.Max(0, PaletteGrid.SelectedIndex),
            StartHidden = StartHiddenSwitch.IsOn,
            HoldUpdates = HoldUpdatesSwitch.IsOn,
            TaskbarStrip = TaskbarStripSwitch.IsOn,
            ShowConversations = ConversationsSwitch.IsOn,
            FlyoutLayout = (FlyoutLayout)Math.Max(0, FlyoutLayoutBox.SelectedIndex),
            FrontIcon = FrontIconSwitch.IsChecked == true,
            FrontName = FrontNameSwitch.IsChecked == true,
            TaskbarBadges = BadgesSwitch.IsOn,
            Chime = ChimeSwitch.IsOn,
            // Set elsewhere, but a save must not drop them.
            UsageByAccount = current.UsageByAccount,
            KeepMainWarm = current.KeepMainWarm,
            SharingExplained = current.SharingExplained,
            DictationEnabled = current.DictationEnabled,
            DictationKey = current.DictationKey,
            DictationCopies = current.DictationCopies,
            DictationHistory = current.DictationHistory,
        });
    }

    // The tiles show the mode that will be in effect, so changing it repaints them.
    private void ThemeBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (PaletteGrid.Items.Count > 0)
        {
            var chosen = PaletteGrid.SelectedIndex;
            var was = _loading;
            _loading = true;
            DrawPalettes();
            PaletteGrid.SelectedIndex = chosen;
            _loading = was;
        }
        Changed(sender, e);
    }

    private void WhatsNew_Click(object sender, RoutedEventArgs e) => App.Instance.ShowWhatsNew();

    private void AutoStart_Toggled(object sender, RoutedEventArgs e)
    {
        if (!_loading) AutoStart.Set(AutoStartSwitch.IsOn);
    }

    private int _debugTaps;
    private DateTime _lastDebugTap;

    /// Seven taps on About's icon, each within two seconds of the last.
    private void CountTowardDebug()
    {
        var now = DateTime.UtcNow;
        _debugTaps = now - _lastDebugTap < TimeSpan.FromSeconds(2) ? _debugTaps + 1 : 1;
        _lastDebugTap = now;
        if (_debugTaps < 7) return;
        _debugTaps = 0;
        DebugWindow.Show();
    }

    private async void ManualClaude_Toggled(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        var wanted = ManualClaudeSwitch.IsOn;
        try { await Task.Run(() => ManualUpdates.SetEnabled(wanted)); }
        catch (IOException ex)
        {
            _loading = true;
            ManualClaudeSwitch.IsOn = !wanted;
            _loading = false;
            ManualClaudeCard.Description = ex is StateBusyException
                ? L10n.Format("Claude's updates were left as they were: {0}", ex.Message)
                : L10n.Text("Claude's updates were left as they were: its settings could not be written.");
        }
        ClaudeUpdateCenter.Redraw();
    }

    private void ReflectUpdate()
    {
        _update = App.AvailableUpdate;
        CheckButton.IsEnabled = true;
        CheckButton.Content = _update is null ? L10n.Text("Check for Updates") : L10n.Format("Install Update {0}", _update.Version);
        ShowStatus(_update is null ? null : L10n.Format("Version {0} is available.", _update.Version));
    }

    private void ReflectDownload()
    {
        if (App.UpdateDownload is not { } fraction) return;
        CheckButton.IsEnabled = false;
        CheckButton.Content = L10n.Format("Downloading… {0}%", (int)Math.Round(fraction * 100));
    }

    // Unlike the flyout, which stays quiet like the Mac dropdown, this page reports the
    // outcome in words: a person who pressed is owed an answer.
    private void Email_Click(object sender, RoutedEventArgs e) =>
        _ = Windows.System.Launcher.LaunchUriAsync(new Uri(Links.Mail()));

    private async void Check_Click(object sender, RoutedEventArgs e)
    {
        if (_update is not null)
        {
            CheckButton.IsEnabled = false;
            CheckButton.Content = L10n.Text("Downloading…");
            if (!await App.Instance.InstallUpdateAsync(_update))
            {
                ReflectUpdate();
                ShowStatus(L10n.Text("The update could not be downloaded."));
            }
            return;
        }

        CheckButton.IsEnabled = false;
        CheckButton.Content = L10n.Text("Checking for Updates…");
        ShowStatus(null);
        try
        {
            var found = await App.Instance.RunUpdateCheckAsync();
            ReflectUpdate();
            if (found is null) ShowStatus(L10n.Text("You’re up to date."));
        }
        catch (GraftUpdates.NotInstalledException)
        {
            ReflectUpdate();
            ShowStatus(L10n.Text("This copy wasn’t installed by Claude Graft’s setup, so it can’t update itself."));
        }
        catch
        {
            ReflectUpdate();
            ShowStatus(L10n.Text("Couldn’t reach the update server."));
        }
    }

    private void ShowStatus(string? text) => AboutCard.Description = text ?? AboutLine;

    /// Each scheme as Windows shows a theme: a small window in its own colours, its
    /// sidebar, a card on its content and a bar of its accent.
    private void DrawPalettes()
    {
        var dark = (AppTheme)Math.Max(0, ThemeBox.SelectedIndex) switch
        {
            AppTheme.Light => false,
            AppTheme.Dark => true,
            _ => new Windows.UI.ViewManagement.UISettings().GetColorValue(Windows.UI.ViewManagement.UIColorType.Background).R < 128,
        };
        static Microsoft.UI.Xaml.Media.SolidColorBrush Paint(Rgb c) => new(Windows.UI.Color.FromArgb(0xFF, c.R, c.G, c.B));

        PaletteGrid.Items.Clear();
        foreach (var palette in Enum.GetValues<AppPalette>())
        {
            var c = Palettes.For(palette, dark, palette == AppPalette.Accent ? SystemAccent() : null);
            var window = new Grid { Width = 98, Height = 62, Background = Paint(c.Content) };
            window.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
            window.ColumnDefinitions.Add(new ColumnDefinition());
            window.Children.Add(new Border { Background = Paint(c.Sidebar) });
            var card = new Border
            {
                Background = Paint(c.Card), BorderBrush = Paint(c.Divider), BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(3), Margin = new Thickness(26, 10, 8, 10),
                Child = new Border
                {
                    Background = Paint(c.Accent), CornerRadius = new CornerRadius(2), Width = 18, Height = 5,
                    HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 5, 5),
                },
            };
            Grid.SetColumnSpan(card, 2);
            window.Children.Add(card);
            var tile = new Border { CornerRadius = new CornerRadius(4), Child = window };
            ToolTipService.SetToolTip(tile, Palettes.Title(palette));
            var item = new GridViewItem { Content = tile, Padding = new Thickness(0), Margin = new Thickness(0, 0, 6, 6) };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(item, Palettes.Title(palette));
            PaletteGrid.Items.Add(item);
        }
    }

    private static Rgb SystemAccent()
    {
        var c = new Windows.UI.ViewManagement.UISettings().GetColorValue(Windows.UI.ViewManagement.UIColorType.Accent);
        return new Rgb(c.R, c.G, c.B);
    }
}
