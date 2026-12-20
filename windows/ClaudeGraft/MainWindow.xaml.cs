using System.Runtime.InteropServices;
using ClaudeGraft.Core;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Data;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;

namespace ClaudeGraft;

/// <summary>
/// The profile manager. Closing it hides it back to the tray rather than
/// quitting — the app keeps running in the notification area, as the Mac build
/// keeps running in the menu bar. Quit is a deliberate act from the tray menu.
/// </summary>
public sealed partial class MainWindow : Window
{
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);

    public MainWindow()
    {
        InitializeComponent();
        ToolTipService.SetToolTip(SourceLink, Links.Source);

        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        RootGrid.SizeChanged += (_, e) =>
        {
            if (!_paneMoving) DispatcherQueue.TryEnqueue(SettleGraftGap);
        };
        ClaudeGroup.RegisterPropertyChangedCallback(NavigationViewItem.IsExpandedProperty, (_, _) => QueueSidebarFit());
        // Square over the rail's highlights, which sit 4 in from the edge; WinUI puts it at 2.
        // WinUI rules off the footer only while the items above it overflow; the footer draws
        // its own, always, and WinUI's would sit doubled on top of it.
        Sections.Loaded += (_, _) =>
        {
            if (Named<FrameworkElement>(Sections, "VisualItemsSeparator", _ => true) is { } rule) rule.Opacity = 0;
            if (MenuScroller is { } list) list.SizeChanged += (_, _) => QueueSidebarFit();
            DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, FitSidebarHeight);
            QueueSidebarFit();
        };
        AppTitleBar.Loaded += (_, _) =>
        {
            if (Named<Button>(AppTitleBar, "PART_PaneToggleButton", _ => true) is { } toggle)
            {
                toggle.Margin = new Thickness(4, 0, 0, 0);
                // The rail's highlight in size; it once took its height from the heading beside it.
                toggle.Width = 40;
                toggle.Height = 36;
                toggle.VerticalAlignment = VerticalAlignment.Center;
            }
        };
        // The icon ships packed as an app resource, not a loose file, so this
        // path is absent in an unpackaged install — and SetIcon throwing on it
        // used to abort the rest of the constructor, navigation included, which
        // is a window that opens with no content behind the title bar. A window
        // titled by its resource icon is fine without this; a missing decoration
        // must not cost the profile list.
        var iconPath = System.IO.Path.Combine(System.AppContext.BaseDirectory, "Assets/AppIcon.ico");
        if (System.IO.File.Exists(iconPath)) AppWindow.SetIcon(iconPath);

        ApplyAppearance();
        App.SettingsChanged += ApplyAppearance;
        App.SharingChanged += ShowPi;
        // The window only hides, so this outlives every close, but drop the
        // handler if it is ever truly closed rather than leak onto a dead window.
        Closed += (_, _) => { App.SettingsChanged -= ApplyAppearance; App.SharingChanged -= ShowPi; };
        ShowPi();
        // Pi is installed outside Graft, so look again whenever the window is brought back.
        Activated += (_, e) => { if (e.WindowActivationState != WindowActivationState.Deactivated) ShowPi(); };

        var hwnd = Win32Interop.GetWindowFromWindowId(AppWindow.Id);
        // Tall enough for two cards without scrolling, but never past a small or
        // heavily scaled screen, and centred so the extra height is not pushed off it.
        var scale = GetDpiForWindow(hwnd) / 96.0;
        var work = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var width = Math.Min((int)(1100 * scale), work.Width);
        var height = Math.Min((int)(670 * scale), (int)(work.Height * 0.9));
        AppWindow.MoveAndResize(new RectInt32(
            work.X + (work.Width - width) / 2, work.Y + (work.Height - height) / 2, width, height));
        // No smaller than the size every page is laid out to fit; narrower, the heading and
        // the page's rows folded into a column of single letters.
        if (AppWindow.Presenter is OverlappedPresenter frame)
        {
            frame.PreferredMinimumWidth = Math.Min((int)(820 * scale), work.Width);
            frame.PreferredMinimumHeight = Math.Min((int)(560 * scale), work.Height);
        }

        // WinUI empties the window before Windows animates it out, so the close
        // animation plays over the real content first and the window goes after.
        AppWindow.Closing += async (sender, args) =>
        {
            if (_closing) return;
            args.Cancel = true;
            _closing = true;
            sender.Hide();
            await Task.Delay(300);
            FinishClose();
        };
        _historyButtons = new HistoryButtons(this, RootGrid, () => Walk(back: true), () => Walk(back: false));
        RootFrame.Navigate(typeof(MainPage));
        if (RootFrame.Content is MainPage page)
        {
            page.ClaudesChanged += RebuildClaudes;
            page.HeadingChanged += ShowHeading;
        }
        RebuildClaudes();
    }

    /// The chosen Claude's name and state, or the section's name, as the Mac's
    /// window title and subtitle.
    private void ShowHeading()
    {
        var tag = (Sections.SelectedItem as NavigationViewItem)?.Tag as string;
        (string Title, string Subtitle) heading = tag switch
        {
            "accounts" => (L10n.Text("Accounts"), L10n.Text("Order of use")),
            "command-line" => (L10n.Text("Claude Code CLI"), L10n.Text("Shared usage")),
            "pi" => (L10n.Text("Pi"), L10n.Text("Shared usage")),
            "analytics" => (L10n.Text("Analytics"), L10n.Text("Claude Code tokens on this PC")),
            "dictation" => (L10n.Text("Dictation"), L10n.Text("Claude's built-in dictation, in any app")),
            "artifacts" => (L10n.Text("Artifacts"), L10n.Text("Every account")),
            "projects" => (L10n.Text("Projects"), L10n.Text("Every account")),
            "search" => (L10n.Text("Chats"), L10n.Text("Every account")),
            "guide" => (L10n.Text("How to Use Graft"), "Claude Graft"),
            "settings" => (L10n.Text("Settings"), "Claude Graft"),
            _ => RootFrame.Content is MainPage page ? page.Heading : ("Claude", ""),
        };
        HeadingTitle.Text = heading.Title;
        HeadingSubtitle.Text = heading.Subtitle;
        Title = heading.Title == "Claude Graft" ? heading.Title : $"{heading.Title} · Claude Graft";
    }

    // Folded to WinUI's icon rail.
    private const double PaneWidth = 240;
    private const double RailWidth = 48;
    private bool _paneMoving, _paneOpen = true, _fitQueued;
    private SidebarRows _sidebar = SidebarRows.Normal;
    private double PaneExpansion => Math.Clamp((Sections.OpenPaneLength - RailWidth) / (PaneWidth - RailWidth), 0, 1);
    private FrameworkElement? _paneItems;
    private readonly Dictionary<NavigationViewItemHeader, double> _headerHeights = [];
    private IEnumerable<NavigationViewItemHeader> Headers => (NavigationViewItemHeader[])[ClaudeHeader, EveryAccountHeader, GraftHeader];

    // The sidebar's width is walked frame by frame, both ways, so the page and the title
    // reflow with it; WinUI's own show slid the pane alone and dropped it on hide.
    private void AppTitleBar_PaneToggleRequested(TitleBar sender, object args)
    {
        if (_paneMoving) return;
        _paneMoving = true;
        var opening = !_paneOpen;
        // The footer goes first and comes back last, so the sliding icons never cross it.
        if (opening) MovePane(true);
        else FadeFooter(0, 80, () => MovePane(false));
    }

    private void MovePane(bool opening)
    {
        // At the rail an open Claudes group leaves its rows' height as a gap under the icons,
        // so it folds with the pane and opens again as the pane does.
        if (!opening) { _claudesWereOpen = ClaudeGroup.IsExpanded; ClaudeGroup.IsExpanded = false; }
        else if (_claudesWereOpen) ClaudeGroup.IsExpanded = true;
        PaneFooterPanel.Visibility = Visibility.Collapsed;
        if (Named<FrameworkElement>(Sections, "PaneContentGrid", _ => true) is { } items)
        {
            items.HorizontalAlignment = HorizontalAlignment.Left;
            _paneItems = items;
        }
        if (!opening) _graftGap = RailGap();
        var started = DateTime.UtcNow;
        void Step(object? _, object __)
        {
            var t = Math.Min(1, (DateTime.UtcNow - started).TotalMilliseconds / Motion.Ms(220));
            var eased = 1 - Math.Pow(1 - t, 3);
            SetPane(RailWidth + (PaneWidth - RailWidth) * (opening ? eased : 1 - eased));
            DropGraftItems(opening ? 1 - eased : eased);
            if (t < 1) return;
            CompositionTarget.Rendering -= Step;
            if (opening)
            {
                PaneFooterPanel.Opacity = 0;
                PaneFooterPanel.Visibility = Visibility.Visible;
                FadeFooter(1, 150, null);
            }
            else SettleGraftGap();
            _paneOpen = opening;
            _paneMoving = false;
            QueueSidebarFit();
        }
        CompositionTarget.Rendering += Step;
    }

    private bool _claudesWereOpen;


    // At the rail Settings and the guide sit at the foot of the pane; open, they follow the list.
    // A spacer in the list grows to push them down, so they move in the same layout pass as
    // everything above them; moving them by measurement always ran a frame behind and shook.
    private double _graftGap, _graftShare;

    private ScrollViewer? MenuScroller => Named<ScrollViewer>(Sections, "MenuItemsScrollViewer", _ => true);

    // The room left under the list at the rail: headings fold away there, and the Claudes are closed.
    private double RailGap()
    {
        if (MenuScroller is not { } list) return 0;
        Sections.UpdateLayout();
        var content = ListBottom(list) - (GraftGap.Visibility == Visibility.Visible ? GraftGap.Height : 0);
        if (PaneExpansion > 0)
            content -= Headers.Sum(h => h.ActualHeight + h.Margin.Top + h.Margin.Bottom);
        // A pixel's overshoot makes the list scrollable, and its scroll bar then shows at the rail.
        return Math.Max(0, Math.Floor(list.ViewportHeight - content) - 2);
    }

    private void DropGraftItems(double share)
    {
        _graftShare = share;
        var height = Math.Round(_graftGap * share);
        GraftGap.Height = height;
        GraftGap.Visibility = height > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    // The list's own extent stretches to fill the pane, so its content ends where its last row does.
    private double ListBottom(ScrollViewer list) =>
        Sections.MenuItems.OfType<NavigationViewItem>().LastOrDefault() is { } last
            ? last.TransformToVisual(list).TransformPoint(default).Y + last.ActualHeight + last.Margin.Bottom
            : 0;

    // At rest the gap is measured outright, which also covers the window being resized at the rail.
    private void SettleGraftGap()
    {
        if (_graftShare == 0 || MenuScroller is not { } list) return;
        Sections.UpdateLayout();
        var content = ListBottom(list) - (GraftGap.Visibility == Visibility.Visible ? GraftGap.Height : 0);
        _graftGap = Math.Max(0, Math.Floor(list.ViewportHeight - content) - 2);
        DropGraftItems(1);
    }

    // Grows the opening window until every sidebar row shows without scrolling, as
    // far as the screen allows; only on first layout, so a size the user set stands.
    private bool _heightFitted;
    private void FitSidebarHeight()
    {
        if (_heightFitted || MenuScroller is not { } list) return;
        _heightFitted = true;
        Sections.UpdateLayout();
        var content = ListBottom(list) - (GraftGap.Visibility == Visibility.Visible ? GraftGap.Height : 0);
        var overflow = Math.Ceiling(content - list.ViewportHeight) + 2;
        if (overflow <= 2) return;
        var scale = GetDpiForWindow(Win32Interop.GetWindowFromWindowId(AppWindow.Id)) / 96.0;
        var work = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var size = AppWindow.Size;
        var height = Math.Min(size.Height + (int)Math.Ceiling(overflow * scale), work.Height);
        AppWindow.MoveAndResize(new RectInt32(AppWindow.Position.X, work.Y + (work.Height - height) / 2, size.Width, height));
    }

    private void FadeFooter(double to, double milliseconds, Action? then)
    {
        var from = PaneFooterPanel.Opacity;
        var started = DateTime.UtcNow;
        void Step(object? _, object __)
        {
            var t = Math.Min(1, (DateTime.UtcNow - started).TotalMilliseconds / Motion.Ms(milliseconds));
            PaneFooterPanel.Opacity = from + (to - from) * t;
            if (t < 1) return;
            CompositionTarget.Rendering -= Step;
            then?.Invoke();
        }
        CompositionTarget.Rendering += Step;
    }


    private void SetPane(double width)
    {
        Sections.OpenPaneLength = width;
        Heading.Margin = new Thickness(width + 22, 0, 140, 0);
        // Headings and the footer would show cut off beside the icons, so they fade with the width.
        var shown = PaneExpansion;
        PaneFooterPanel.Opacity = shown;
        PaneFooterPanel.IsHitTestVisible = shown > 0.99;
        Theming.SelectionFill(shown);
        // The items narrow with the pane, so a highlight stops short of the page as WinUI's does;
        // their headings and second lines fold away so the icons close up toward the top.
        if (_paneItems is not null) _paneItems.Width = width;
        FitSidebarRows();
        ShapePageEdge();
    }

    private void QueueSidebarFit()
    {
        if (_paneMoving || _fitQueued) return;
        _fitQueued = DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            _fitQueued = false;
            if (_paneMoving || MenuScroller is not { } list) return;
            // Expanding the group creates its rows after the property changes.
            Sections.UpdateLayout();
            var rows = Sections.MenuItems.OfType<NavigationViewItem>().Count(i => i.Visibility == Visibility.Visible);
            var children = ClaudeGroup.IsExpanded
                ? ClaudeGroup.MenuItems.OfType<NavigationViewItem>().Where(i => i.Visibility == Visibility.Visible).ToArray()
                : [];
            _sidebar = SidebarRows.Fit(list.ViewportHeight, rows + children.Length, _paneOpen ? Headers.Count() : 0,
                children.Count(i => i.Content is Grid));
            FitSidebarRows();
        });
    }

    private void FitSidebarRows()
    {
        var shown = PaneExpansion;
        foreach (var header in Headers)
        {
            if (!_headerHeights.TryGetValue(header, out var natural) || natural == 0) _headerHeights[header] = natural = header.ActualHeight;
            // At minimum height, keep the shortcut names and their Open buttons above the footer.
            header.Visibility = _sidebar.Compact || shown == 0 ? Visibility.Collapsed : Visibility.Visible;
            header.MaxHeight = shown == 1 ? double.PositiveInfinity : natural * shown;
            header.Opacity = shown;
        }
        ClaudeCount.Opacity = shown;
        ClaudeCount.Visibility = shown == 0 ? Visibility.Collapsed : Visibility.Visible;
        foreach (var item in Sections.MenuItems.Concat(Sections.FooterMenuItems).Concat(ClaudeGroup.MenuItems).OfType<NavigationViewItem>())
        {
            // WinUI's own fold drops the item's right-hand margin so the icon fills the highlight;
            // this fold never changes its state, so the margin goes with the width instead.
            if (Named<Grid>(item, "ContentGrid", _ => true) is { } inner)
            {
                inner.Margin = new Thickness(0, 0, 14 * shown, 0);
                inner.MinHeight = _sidebar.Height;
            }
            if (!_paneMoving && Named<Grid>(item, "LayoutRoot", _ => true) is { } row)
            {
                row.MinHeight = _sidebar.Height;
                row.Margin = new Thickness(4, _sidebar.Inset, 4, _sidebar.Inset);
            }
            // A Claude row's words sit in a strip beside its Open button, so the strip fades
            // too, and goes only at the rail, where its words would wrap the row tall.
            var words = item.Content as StackPanel;
            if (item.Content is Grid strip)
            {
                strip.Opacity = shown;
                strip.Visibility = shown > 0 ? Visibility.Visible : Visibility.Collapsed;
                words = strip.Children.OfType<StackPanel>().FirstOrDefault();
                if (strip.Children.OfType<Button>().FirstOrDefault() is { } open)
                    open.Height = Math.Min(32, _sidebar.Height);
            }
            if (words is { Children.Count: > 1 })
            {
                var inset = _sidebar.Compact ? 0 : 6 * shown;
                words.Margin = new Thickness(0, inset, 0, inset);
                if (words.Children[0] is TextBlock name)
                {
                    name.TextWrapping = TextWrapping.NoWrap;
                    name.TextTrimming = TextTrimming.CharacterEllipsis;
                }
                if (words.Children[1] is TextBlock caption)
                {
                    caption.Visibility = _sidebar.Compact ? Visibility.Collapsed : Visibility.Visible;
                    caption.TextWrapping = shown == 1 ? TextWrapping.Wrap : TextWrapping.NoWrap;
                    caption.TextTrimming = TextTrimming.CharacterEllipsis;
                    caption.MaxLines = 2;
                    caption.MaxHeight = shown == 1 ? double.PositiveInfinity : 20 * shown;
                    caption.Opacity = shown;
                }
            }
        }
    }

    private Grid? _contentGrid;

    // WinUI resets the frame's corner itself as the pane changes, after this has run,
    // so the frame is held to its shape whenever its corner changes.
    private void ShapePageEdge()
    {
        // The page's frame, not a sidebar item's part of the same name: the one holding the page.
        if (_contentGrid is null && Named<Grid>(Sections, "ContentGrid", g => g.ActualHeight > 200) is { } grid)
        {
            _contentGrid = grid;
            grid.RegisterPropertyChangedCallback(Grid.CornerRadiusProperty, (_, _) => ShapePageEdge());
        }
        if (_contentGrid is null) return;
        var corner = new CornerRadius(8, 0, 0, 0);
        if (_contentGrid.CornerRadius != corner) _contentGrid.CornerRadius = corner;
        var edge = new Thickness(1, 1, 0, 0);
        if (_contentGrid.BorderThickness != edge) _contentGrid.BorderThickness = edge;
    }

    private static T? Named<T>(DependencyObject root, string name, Func<T, bool> which) where T : FrameworkElement
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is T found && found.Name == name && which(found)) return found;
            if (Named(child, name, which) is { } deeper) return deeper;
        }
        return null;
    }

    private bool _rebuilding;
    private string _builtSignature = "";

    /// One entry per Claude, from the page's own rows, so the sidebar and the page
    /// can never disagree about which Claudes there are.
    private void RebuildClaudes()
    {
        if (RootFrame.Content is not MainPage page || _rebuilding) return;
        NewClaudeItem.Visibility = page.SetupReady ? Visibility.Visible : Visibility.Collapsed;
        // A draft is no Claude in the list yet, so nothing there is chosen.
        if (page.Drafting && Sections.SelectedItem is not null)
        {
            _rebuilding = true;
            Sections.SelectedItem = null;
            _rebuilding = false;
        }
        else if (!page.Drafting && Sections.SelectedItem is null) SelectFocused(page);
        ClaudeCount.Value = page.Rows.Count;
        // Entries made afresh have no indicator to slide from, so a choice that
        // changed no Claude leaves them where they are.
        var signature = string.Join("\n", page.Rows.Select(r => $"{r.Key}|{r.Name}|{r.SourceLabel}|{r.Shortcut?.Source.Kind}|{r.Shortcut?.InstalledName}"));
        if (signature == _builtSignature) return;
        _builtSignature = signature;
        _rebuilding = true;
        try
        {
            var items = ClaudeGroup.MenuItems;
            foreach (var old in items.OfType<NavigationViewItem>().Where(i => ((string?)i.Tag)?.StartsWith("claude:") == true).ToList())
                items.Remove(old);
            var showingClaude = Sections.SelectedItem is not NavigationViewItem { Tag: string t } || t.StartsWith("claude:");
            foreach (var row in page.Rows.ToList())
            {
                var line = row.Shortcut is null ? L10n.Text("Installed normally")
                    : row.Shortcut.InstalledName is null ? L10n.Text("Not created yet") : row.SourceLabel;
                var words = new StackPanel { Spacing = 1, Margin = new Thickness(0, 6, 0, 6) };
                words.Children.Add(new TextBlock { Text = row.Name, TextTrimming = TextTrimming.CharacterEllipsis });
                var caption = new TextBlock
                {
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
                    Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
                };
                caption.SetBinding(TextBlock.TextProperty, new Binding { Source = row, Path = new PropertyPath(nameof(ShortcutRow.SidebarCaption)) });
                words.Children.Add(caption);
                var glyph = row.Shortcut is null ? "\uE80F" : row.Shortcut.Source.Kind == SourceKind.Own ? "\uEA3A" : "\uE71B";
                var openRow = row;
                var open = new Button
                {
                    Content = new FontIcon { Glyph = "", FontSize = 14 },
                    Width = 32, Height = 32, MinHeight = 0, Padding = new Thickness(0), Margin = new Thickness(4, 0, -10, 0),
                    Background = new SolidColorBrush(Colors.Transparent), BorderThickness = new Thickness(0),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                open.Content = WithOpeningRing((FontIcon)open.Content, row);
                open.SetBinding(Control.IsEnabledProperty, new Binding { Source = row, Path = new PropertyPath(nameof(ShortcutRow.CanPressOpen)) });
                ToolTipService.SetToolTip(open, L10n.Format("Open {0}", row.Name));
                AutomationProperties.SetName(open, L10n.Format("Open {0}", row.Name));
                AutomationProperties.SetAutomationId(open, Spoken.Id("sidebar", row.Key, "open"));
                open.SetBinding(UIElement.VisibilityProperty, new Binding { Source = row, Path = new PropertyPath(nameof(ShortcutRow.QuickOpenVisibility)) });
                // A Button takes its own press, so opening a Claude leaves the page shown where it was.
                open.Click += async (_, _) => { if (RootFrame.Content is MainPage current) await current.OpenAsync(openRow); };
                var strip = new Grid { HorizontalAlignment = HorizontalAlignment.Stretch };
                strip.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                strip.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                strip.Children.Add(words);
                Grid.SetColumn(open, 1);
                strip.Children.Add(open);
                var item = new NavigationViewItem
                {
                    Content = strip, Tag = "claude:" + row.Key, Icon = new FontIcon { Glyph = glyph },
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                };
                if (!_paneOpen) strip.Visibility = Visibility.Collapsed;
                AutomationProperties.SetName(item, $"{row.Name}, {line}");
                ToolTipService.SetToolTip(item, $"{row.Name}, {line}");
                AutomationProperties.SetAutomationId(item, "sidebar." + row.Key);
                // New Shortcut stays last, under the Claudes it adds to.
                items.Insert(items.IndexOf(NewClaudeItem), item);
                if (showingClaude && row.Key == page.Focused) Sections.SelectedItem = item;
            }
            FitSidebarRows();
            QueueSidebarFit();
        }
        finally { _rebuilding = false; }
    }

    /// The glyph gives way to a ring while the row opens; the button keeps its size either way.
    private static Grid WithOpeningRing(FontIcon glyph, ShortcutRow row)
    {
        var ring = new ProgressRing
        {
            Width = 16, Height = 16, IsActive = true,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetAccessibilityView(ring, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        ring.SetBinding(UIElement.VisibilityProperty, new Binding { Source = row, Path = new PropertyPath(nameof(ShortcutRow.OpeningVisibility)) });
        glyph.SetBinding(UIElement.VisibilityProperty, new Binding { Source = row, Path = new PropertyPath(nameof(ShortcutRow.NotOpeningVisibility)) });
        var both = new Grid();
        both.Children.Add(glyph);
        both.Children.Add(ring);
        return both;
    }

    private void SelectFocused(MainPage page)
    {
        var tag = "claude:" + page.Focused;
        if (ClaudeGroup.MenuItems.OfType<NavigationViewItem>().FirstOrDefault(i => (string?)i.Tag == tag) is { } item)
        {
            _rebuilding = true;
            Sections.SelectedItem = item;
            _rebuilding = false;
        }
    }

    private async void Sections_ItemInvoked(NavigationView sender, NavigationViewItemInvokedEventArgs args)
    {
        // At the rail the Claudes' rows have no room, so opening the group opens the pane with it.
        if (args.InvokedItemContainer == ClaudeGroup && !_paneOpen && !_paneMoving)
        {
            DispatcherQueue.TryEnqueue(() =>
            {
                ClaudeGroup.IsExpanded = false;
                _claudesWereOpen = true;
                AppTitleBar_PaneToggleRequested(AppTitleBar, EventArgs.Empty);
            });
            return;
        }
        var tag = (args.InvokedItemContainer as NavigationViewItem)?.Tag as string;
        // Selecting what is already selected raises no SelectionChanged, so Settings is taken back to its hub here.
        if (tag == "settings" && SectionFrame.Content is SettingsPage settings) settings.ShowHub();
        if (RootFrame.Content is not MainPage page) return;
        if (tag == "new")
        {
            ShowClaudes();
            await page.AddAsync();
        }
    }

    private async void ClaudeRestart_Requested()
    {
        if (RootFrame.Content is MainPage page) await page.ConfirmRestartClaudesAsync();
    }

    // A stretched row is not clipped to the compact rail, so its words would spill over the page.
    private void Sections_SelectionChanged(Microsoft.UI.Xaml.Controls.NavigationView sender, Microsoft.UI.Xaml.Controls.NavigationViewSelectionChangedEventArgs args)
    {
        var tag = (args.SelectedItem as Microsoft.UI.Xaml.Controls.NavigationViewItem)?.Tag as string;
        var claudes = tag is null || tag.StartsWith("claude:");
        DispatcherQueue.TryEnqueue(ShowHeading);
        if (claudes && !_rebuilding && tag is not null && RootFrame.Content is MainPage page) page.Focus(tag["claude:".Length..]);
        // Hidden, not collapsed: brought back from collapsed, the Claudes' page was laid out
        // afresh in the frames the sidebar's indicator was sliding through, and it stuttered.
        RootFrame.Opacity = claudes ? 1 : 0;
        RootFrame.IsHitTestVisible = RootFrame.IsEnabled = claudes;
        AutomationProperties.SetAccessibilityView(RootFrame, claudes ? Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Content : Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        var view = CodeSection(tag);
        SectionView.Content = view;
        SectionView.Visibility = view is null ? Visibility.Collapsed : Visibility.Visible;
        SectionFrame.Visibility = claudes || view is not null ? Visibility.Collapsed : Visibility.Visible;
        if (!_walking && tag is not null) _history.Visit(new Place(tag));
        if (view is null) NavigateSection(tag, claudes);
        WatchSettings();
        _leftClaudes = !claudes;
    }

    // Frame.Navigate resolves a managed page through WinRT activation, whose
    // type lookup can fault for code-only views.
    private FrameworkElement? CodeSection(string? tag) => tag switch
    {
        "pi" => new CommandLinePage(UsageSharing.PiKey) { Manager = RootFrame.Content as MainPage, ChangeOrder = ShowAccounts },
        _ => null,
    };

    private void ShowAccounts() => Sections.SelectedItem = Sections.MenuItems.OfType<NavigationViewItem>().First(item => Equals(item.Tag, "accounts"));

    private void NavigateSection(string? tag, bool claudes)
    {
        var section = tag switch
        {
            "command-line" => typeof(CommandLinePage), "guide" => typeof(GuidePage), "accounts" => typeof(AccountsPage),
            "analytics" => typeof(AnalyticsPage), "artifacts" => typeof(ArtifactsPage), "projects" => typeof(ProjectsPage),
            "search" => typeof(SearchPage), "dictation" => typeof(DictationPage),
            "settings" => typeof(SettingsPage), _ => null,
        };
        if (section is not null)
        {
            SectionFrame.Navigate(section, null, new Microsoft.UI.Xaml.Media.Animation.EntranceNavigationTransitionInfo());
            if (SectionFrame.Content is CommandLinePage cli)
            {
                cli.Manager = RootFrame.Content as MainPage;
                cli.ChangeOrder = ShowAccounts;
            }
            SectionFrame.BackStack.Clear();
        }
        else if (claudes && !_rebuilding && _leftClaudes && RootFrame.Content is MainPage back)
        {
            back.Replay();
            // A blank page stands in the hidden frame, so returning to the section it held is a real
            // navigation: opening the page already shown plays no transition.
            SectionFrame.Navigate(typeof(ClaudeHostPage), null, new Microsoft.UI.Xaml.Media.Animation.SuppressNavigationTransitionInfo());
            SectionFrame.BackStack.Clear();
        }
    }

    private bool _leftClaudes;

    private readonly NavigationHistory _history = new();
    private HistoryButtons? _historyButtons;
    private SettingsPage? _watchedSettings;
    private bool _walking;

    // Settings' categories are places of their own, so back from one lands on the hub.
    private void WatchSettings()
    {
        if (SectionFrame.Content is not SettingsPage settings || ReferenceEquals(settings, _watchedSettings)) return;
        _watchedSettings = settings;
        settings.PlaceChanged += category =>
        {
            if (!_walking && (Sections.SelectedItem as NavigationViewItem)?.Tag is "settings") _history.Visit(new Place("settings", category));
        };
    }

    private void Walk(bool back)
    {
        _walking = true;
        try
        {
            Place place;
            while (back ? _history.TryBack(out place) : _history.TryForward(out place))
                if (Show(place)) break;
        }
        finally { _walking = false; }
    }

    // False for a place whose row is gone (a Claude removed since), so the walk goes on past it.
    private bool Show(Place place)
    {
        var item = Sections.MenuItems.Concat(ClaudeGroup.MenuItems).OfType<NavigationViewItem>()
            .FirstOrDefault(i => (string?)i.Tag == place.Section && i.Visibility == Visibility.Visible);
        if (item is null) return false;
        if (!ReferenceEquals(Sections.SelectedItem, item)) Sections.SelectedItem = item;
        if (place.Section == "settings" && SectionFrame.Content is SettingsPage settings) settings.ShowPlace(place.Detail);
        return true;
    }

    private void ShowPi()
    {
        var visible = PiHarness.Installed
            || UsageSharing.Load().Lenders.GetValueOrDefault(UsageSharing.PiKey) is { Count: > 0 }
            || ReferenceEquals(Sections.SelectedItem, PiItem) ? Visibility.Visible : Visibility.Collapsed;
        if (PiItem.Visibility == visible) return;
        PiItem.Visibility = visible;
        QueueSidebarFit();
        // At the rail the row moves where Settings and the guide are pushed to.
        if (!_paneMoving) DispatcherQueue.TryEnqueue(SettleGraftGap);
    }

    // Graft is one author's app carried to Windows by another; a tip can go to either.
    private void Donate_Click(object sender, RoutedEventArgs e) => ShowSupport();

    private bool _showingNews;
    internal async void ShowWhatsNew()
    {
        if (_showingNews) return;
        _showingNews = true;
        try
        {
            Show();
            if (Content is FrameworkElement root && root.XamlRoot == null)
            {
                var loaded = new TaskCompletionSource();
                root.Loaded += (_, _) => loaded.TrySetResult();
                await loaded.Task;
            }
            var line = WhatsNew.Line(Updater.Current);
            if (line != "2.3") { await Windows.System.Launcher.LaunchUriAsync(new Uri(Links.Releases)); return; }
            var list = new StackPanel { Spacing = 8 };
            foreach (var item in new[] { L10n.Text("A page for every account"), L10n.Text("Auto-start"),
                L10n.Text("A conversation stays on its account"), L10n.Text("More than one organization") })
                list.Children.Add(new TextBlock { Text = item, TextWrapping = TextWrapping.Wrap });
            list.Children.Add(new HyperlinkButton { Content = L10n.Text("All Release Notes"), NavigateUri = new Uri(Links.Releases) });
            var dialog = new ContentDialog { XamlRoot = Content.XamlRoot, Title = L10n.Text("What’s New in Claude Graft"),
                Content = list, PrimaryButtonText = L10n.Text("Continue"), SecondaryButtonText = L10n.Text("Donate") };
            var result = await dialog.ShowAsync();
            var news = WhatsNew.Load();
            (news with { Seen = line, Asked = line }).Save();
            if (result == ContentDialogResult.Secondary) ShowSupport();
            else if (news.Asked != line)
            {
                var ask = new ContentDialog { XamlRoot = Content.XamlRoot, Title = L10n.Text("Support Claude Graft"),
                    Content = L10n.Text("Graft is free. A tip on Ko-fi keeps it worked on."), PrimaryButtonText = L10n.Text("Donate"), CloseButtonText = L10n.Text("Not Now") };
                if (await ask.ShowAsync() == ContentDialogResult.Primary) ShowSupport();
            }
        }
        catch (System.Runtime.InteropServices.COMException) { }
        finally { _showingNews = false; }
    }

    public async void ShowSupport()
    {
        Show();
        // A window first shown from the tray has no XamlRoot until its content loads.
        if (Content is FrameworkElement root && root.XamlRoot is null)
        {
            var loaded = new TaskCompletionSource();
            root.Loaded += (_, _) => loaded.TrySetResult();
            await loaded.Task;
        }
        // Only one dialog may be open in a window; a second throws.
        if (VisualTreeHelper.GetOpenPopupsForXamlRoot(Content.XamlRoot).Any(p => p.Child is ContentDialog)) return;
        var dialog = new ContentDialog
        {
            XamlRoot = Content.XamlRoot,
            Title = L10n.Text("Support Claude Graft"),
            CloseButtonText = L10n.Text("Close"),
            CloseButtonStyle = (Style)Application.Current.Resources["DialogNeutralButtonStyle"],
        };
        var list = new StackPanel { Spacing = 8, Width = 340 };
        list.Children.Add(new TextBlock
        {
            Text = L10n.Text("Graft is free. A tip on Ko-fi keeps it worked on."),
            TextWrapping = TextWrapping.Wrap,
            Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
            Margin = new Thickness(0, 0, 0, 6),
        });
        list.Children.Add(Tip(L10n.Text("The original author"), L10n.Text("Made Claude Graft for the Mac"),
            L10n.Text("Support the original author on Ko-fi"), Links.SupportAuthor, "support.author", dialog));
        list.Children.Add(Tip(L10n.Text("The Windows maintainer"), L10n.Text("Brought it to Windows"),
            L10n.Text("Support the Windows maintainer on Ko-fi"), Links.SupportWindows, "support.windows", dialog));
        dialog.Content = list;
        Dialogs.Prepare(dialog, Content.XamlRoot);
        try { await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException) { }   // a dialog opened meanwhile
    }

    private static Button Tip(string who, string what, string spoken, string url, string id, ContentDialog dialog)
    {
        var text = new StackPanel { Spacing = 1 };
        text.Children.Add(new TextBlock { Text = who });
        text.Children.Add(new TextBlock { Text = what, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = Themed.Brush("TextFillColorSecondaryBrush") });
        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(new FontIcon { Glyph = "", FontSize = 16, VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(text, 1);
        row.Children.Add(text);
        var open = new FontIcon { Glyph = "", FontSize = 12, VerticalAlignment = VerticalAlignment.Center,
            Foreground = Themed.Brush("TextFillColorSecondaryBrush") };
        Grid.SetColumn(open, 2);
        row.Children.Add(open);
        var button = new Button { Content = row, HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(14, 10, 14, 10) };
        AutomationProperties.SetName(button, spoken);
        AutomationProperties.SetAutomationId(button, id);
        ToolTipService.SetToolTip(button, url);
        button.Click += (_, _) => { OpenLink(url); dialog.Hide(); };
        return button;
    }
    private void Source_Click(object sender, RoutedEventArgs e) => OpenLink(Links.Source);

    private static void OpenLink(string url) => _ = Windows.System.Launcher.LaunchUriAsync(new Uri(url));

    /// A Claude's page again, for the tray's entries that act on that page; the
    /// one already chosen stays chosen.
    private void ShowClaudes()
    {
        if (Sections.SelectedItem is NavigationViewItem { Tag: string tag } && tag.StartsWith("claude:")) return;
        var focused = RootFrame.Content is MainPage page ? "claude:" + page.Focused : "claude:main";
        Sections.SelectedItem = ClaudeGroup.MenuItems.OfType<NavigationViewItem>().FirstOrDefault(i => (string?)i.Tag == focused)
            ?? ClaudeGroup.MenuItems.OfType<NavigationViewItem>().FirstOrDefault(i => ((string?)i.Tag)?.StartsWith("claude:") == true);
    }

    private bool _closing, _closed, _shown;

    internal void CloseForExit()
    {
        if (_closed) return;
        _closing = true;
        // Detach the non-client input region while its dispatcher can still handle window messages.
        SetTitleBar(null);
        ExtendsContentIntoTitleBar = false;
        FinishClose();
    }

    private void FinishClose()
    {
        if (_closed) return;
        _closed = true;
        Close();
    }
    public bool IsClosing => _closing;

    public void Show()
    {
        // A new window is shown only once its page has been built, or it opens on an empty frame.
        if (!_shown)
        {
            _shown = true;
            DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, ComeForward);
        }
        else ComeForward();
        // The page loads its usage once, when it is first built; every reopen
        // after that has to ask for a fresh read itself, or a first read that
        // came up empty would never be retried. Harmless on the first show, when
        // the list is still filling and there is nothing yet to refresh.
        if (RootFrame.Content is MainPage page) page.OnShown();
    }

    // Activate alone left a window that Graft, running hidden, opened for a launch
    // from Start behind the window in front; the launch hands over the foreground.
    private void ComeForward()
    {
        Activate();
        SetForegroundWindow(WinRT.Interop.WindowNative.GetWindowHandle(this));
    }

    /// An open from the flyout or the tray menu that has a question to ask
    /// first: the flyout closes as soon as a dialog takes the focus.
    public void OpenAsking(ShortcutRow row)
    {
        Show();
        ShowClaudes();
        if (RootFrame.Content is MainPage page) _ = page.OpenAsync(row);
    }

    public void ConfirmRestartClaudes()
    {
        Show();
        ShowClaudes();
        if (RootFrame.Content is MainPage page) _ = page.ConfirmRestartClaudesAsync();
    }

    /// The window, open on the Settings page, for the tray's Settings entry.
    public void ShowSettings()
    {
        Show();
        Sections.SelectedItem = SettingsItem;
        if (SectionFrame.Content is SettingsPage settings) settings.ShowHub();
    }

    /// Dresses the window from the current settings: theme on the content root,
    /// the chosen backdrop, and the title bar to match. Backdrop None leaves the
    /// window with no material, so the root paints an opaque themed surface —
    /// otherwise the window would be see-through onto the desktop.
    private BackdropMaterial? _appliedBackdrop;

    private void ApplyAppearance()
    {
        var settings = App.Settings;
        Theming.Apply(settings);
        Theming.SelectionFill(_paneOpen ? 1 : 0);
        Theming.Refresh(ThemeRoot, Appearance.ToElementTheme(settings.Theme));

        // Only when the material actually changes: assigning SystemBackdrop
        // re-composites the window, which reads as a flash if done for a Done that
        // left the backdrop where it was.
        if (_appliedBackdrop != settings.Backdrop)
        {
            var backdrop = Appearance.ToBackdrop(settings.Backdrop);
            SystemBackdrop = backdrop;
            _appliedBackdrop = settings.Backdrop;
        }

        if (AppWindow is not null && AppWindowTitleBar.IsCustomizationSupported())
            AppWindow.TitleBar.PreferredTheme = settings.Theme switch
            {
                AppTheme.Dark => TitleBarTheme.Dark,
                AppTheme.Light => TitleBarTheme.Light,
                // Not Application.RequestedTheme, which is fixed at startup and
                // left the bar on the old theme after Windows switched.
                _ => TitleBarTheme.UseDefaultAppMode,
            };
    }
}
