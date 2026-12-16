using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

/// One setting after the Community Toolkit's settings card: an icon,
/// a name with a line under it, and the control on the right. Its look is in App.xaml.
public sealed class SettingsCard : ContentControl
{
    public static readonly DependencyProperty HeaderProperty =
        DependencyProperty.Register(nameof(Header), typeof(string), typeof(SettingsCard), new PropertyMetadata(""));
    public static readonly DependencyProperty DescriptionProperty =
        DependencyProperty.Register(nameof(Description), typeof(string), typeof(SettingsCard), new PropertyMetadata("", (o, _) => ((SettingsCard)o).ShowDescription()));
    public static readonly DependencyProperty GlyphProperty =
        DependencyProperty.Register(nameof(Glyph), typeof(string), typeof(SettingsCard), new PropertyMetadata(""));

    public string Header { get => (string)GetValue(HeaderProperty); set => SetValue(HeaderProperty, value); }
    public string Description { get => (string)GetValue(DescriptionProperty); set => SetValue(DescriptionProperty, value); }
    public string Glyph { get => (string)GetValue(GlyphProperty); set => SetValue(GlyphProperty, value); }

    public static readonly DependencyProperty IsClickEnabledProperty =
        DependencyProperty.Register(nameof(IsClickEnabled), typeof(bool), typeof(SettingsCard), new PropertyMetadata(false, (o, _) => ((SettingsCard)o).ShowClickable()));

    /// A card that opens something rather than holding a control: it takes focus, a chevron and the pointer states.
    public bool IsClickEnabled { get => (bool)GetValue(IsClickEnabledProperty); set => SetValue(IsClickEnabledProperty, value); }

    public static readonly DependencyProperty IsExpandableProperty =
        DependencyProperty.Register(nameof(IsExpandable), typeof(bool), typeof(SettingsCard), new PropertyMetadata(false, (o, _) => ((SettingsCard)o).ShowExpanded()));
    public static readonly DependencyProperty IsExpandedProperty =
        DependencyProperty.Register(nameof(IsExpanded), typeof(bool), typeof(SettingsCard), new PropertyMetadata(false, (o, _) => ((SettingsCard)o).ShowExpanded()));
    public static readonly DependencyProperty ChevronGlyphProperty =
        DependencyProperty.Register(nameof(ChevronGlyph), typeof(string), typeof(SettingsCard), new PropertyMetadata("\uE76C"));

    /// The header of a group that opens beneath it: a click expands it instead of raising Click.
    public bool IsExpandable { get => (bool)GetValue(IsExpandableProperty); set => SetValue(IsExpandableProperty, value); }
    public bool IsExpanded { get => (bool)GetValue(IsExpandedProperty); set => SetValue(IsExpandedProperty, value); }
    public string ChevronGlyph { get => (string)GetValue(ChevronGlyphProperty); private set => SetValue(ChevronGlyphProperty, value); }

    public static Visibility Shown(bool on) => on ? Visibility.Visible : Visibility.Collapsed;

    private CornerRadius? _radius;
    private TextBlock? _description;
    private Border? _overlay;
    private TextBlock? _header;
    private FontIcon? _glyph;
    private FontIcon? _chevron;
    private bool _pressed;
    private bool _hover;

    public event Action? GlyphTapped;
    public event Action? Click;

    public SettingsCard()
    {
        PointerEntered += (_, _) => Rest(hover: true);
        PointerExited += (_, _) => { _pressed = false; Rest(hover: false); };
        PointerPressed += (_, _) => { if (IsClickEnabled) { _pressed = true; Rest(hover: true); } };
        PointerCanceled += (_, _) => { _pressed = false; Rest(hover: false); };
        Tapped += (_, e) =>
        {
            if (!IsClickEnabled || InsideControl(e.OriginalSource)) return;
            _pressed = false; Rest(hover: true); Press();
        };
        KeyDown += (_, e) =>
        {
            if (!IsClickEnabled || !ReferenceEquals(e.OriginalSource, this) || e.Key is not (Windows.System.VirtualKey.Enter or Windows.System.VirtualKey.Space)) return;
            e.Handled = true;
            Press();
        };
    }

    protected override void OnApplyTemplate()
    {
        base.OnApplyTemplate();
        _description = GetTemplateChild("DescriptionText") as TextBlock;
        _overlay = GetTemplateChild("StateOverlay") as Border;
        _header = GetTemplateChild("HeaderText") as TextBlock;
        _glyph = GetTemplateChild("GlyphIcon") as FontIcon;
        _chevron = GetTemplateChild("ChevronIcon") as FontIcon;
        // Set here rather than in App.xaml, which loads before Graft's own brushes exist.
        if (_description is not null) _description.Foreground = Themed.Brush("TextFillColorSecondaryBrush");
        if (GetTemplateChild("GlyphIcon") is FontIcon icon) icon.Tapped += (_, _) => GlyphTapped?.Invoke();
        ShowDescription();
        ShowClickable();
    }

    private void Press()
    {
        if (IsExpandable) IsExpanded = !IsExpanded;
        else Click?.Invoke();
    }

    // A switch on the card is its own target; only the rest of the row opens it.
    private bool InsideControl(object source)
    {
        for (var node = source as DependencyObject; node is not null && !ReferenceEquals(node, this); node = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetParent(node))
            if (node is Microsoft.UI.Xaml.Controls.Primitives.ToggleButton or ToggleSwitch or ComboBox or Microsoft.UI.Xaml.Controls.Primitives.ButtonBase) return true;
        return false;
    }

    private void ShowExpanded()
    {
        if (IsExpandable) { IsClickEnabled = true; ChevronGlyph = IsExpanded ? "\uE70E" : "\uE70D"; }
        _radius ??= CornerRadius;
        var r = _radius.Value;
        CornerRadius = IsExpandable && IsExpanded ? new CornerRadius(r.TopLeft, r.TopRight, 0, 0) : r;
        Rest(_hover);
        (FrameworkElementAutomationPeer.FromElement(this) as CardPeer)?.Changed(IsExpanded);
    }

    private void ShowClickable()
    {
        IsTabStop = IsClickEnabled;
        if (_chevron is not null) _chevron.Visibility = IsClickEnabled ? Visibility.Visible : Visibility.Collapsed;
    }

    // Windows Settings gives a card these fills (read off its running Light and Dark themes) in
    // place of its own as it is pointed at, pressed and, for an expander, open; the fade is 83 ms.
    // Here each is laid over the card as the grey step it makes on the page, so the card's tint stays.
    private static readonly (uint Idle, uint Hover, uint Pressed, uint Open) LightFills = (0xB3FFFFFF, 0x80F9F9F9, 0x4DF9F9F9, 0xB3FFFFFF);
    private static readonly (uint Idle, uint Hover, uint Pressed, uint Open) DarkFills = (0x0DFFFFFF, 0x15FFFFFF, 0x08FFFFFF, 0x0FFFFFFF);

    private void Rest(bool hover)
    {
        _hover = hover;
        if (_overlay is null || !IsClickEnabled) return;
        var fills = ActualTheme == ElementTheme.Dark ? DarkFills : LightFills;
        var fill = _pressed ? fills.Pressed : hover ? fills.Hover : IsExpandable && IsExpanded ? fills.Open : fills.Idle;
        _overlay.Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Step(fill, fills.Idle));
        if (!IsExpandable) return;
        _overlay.BorderBrush = _pressed ? Themed.Brush("ControlStrokeColorDefaultBrush") : hover ? ElevationBorder() : Themed.Brush("SubtleFillColorTransparentBrush");
        // The header's words and icons dim to the secondary text colour while pressed.
        Dim(_header, _pressed);
        Dim(_glyph, _pressed);
        Dim(_chevron, _pressed);
    }

    // The overlay that moves the card as far toward black or white as `fill` moves the page
    // from `rest`, both seen over the page colour.
    private static Windows.UI.Color Step(uint fill, uint rest)
    {
        static double Grey(Windows.UI.Color c) => (c.R + c.G + c.B) / 3.0;
        static Windows.UI.Color Of(string key) => ((Microsoft.UI.Xaml.Media.SolidColorBrush)Themed.Brush(key)).Color;
        var page = Grey(Of("ApplicationPageBackgroundThemeBrush"));
        double Seen(uint f) { var a = (f >> 24) / 255.0; return a * (((f >> 16 & 255) + (f >> 8 & 255) + (f & 255)) / 3.0) + (1 - a) * page; }
        var shift = Seen(fill) - Seen(rest);
        var card = Grey(Of("GraftCardBrush"));
        var alpha = Math.Clamp(Math.Abs(shift) / Math.Max(shift < 0 ? card : 255 - card, 1), 0, 1);
        var ink = (byte)(shift < 0 ? 0 : 255);
        return Windows.UI.Color.FromArgb((byte)Math.Round(alpha * 255), ink, ink, ink);
    }

    private static void Dim(FrameworkElement? part, bool pressed)
    {
        switch (part)
        {
            case TextBlock text when pressed: text.Foreground = Themed.Brush("TextFillColorSecondaryBrush"); break;
            case TextBlock text: text.ClearValue(TextBlock.ForegroundProperty); break;
            case FontIcon icon when pressed: icon.Foreground = Themed.Brush("TextFillColorSecondaryBrush"); break;
            case FontIcon icon: icon.ClearValue(IconElement.ForegroundProperty); break;
        }
    }

    // Light at the top edge fading over the first three pixels, as WinUI draws a raised control's rim.
    private static Microsoft.UI.Xaml.Media.Brush ElevationBorder()
    {
        var top = ((Microsoft.UI.Xaml.Media.SolidColorBrush)Themed.Brush("ControlStrokeColorSecondaryBrush")).Color;
        var rest = ((Microsoft.UI.Xaml.Media.SolidColorBrush)Themed.Brush("ControlStrokeColorDefaultBrush")).Color;
        return new Microsoft.UI.Xaml.Media.LinearGradientBrush
        {
            MappingMode = Microsoft.UI.Xaml.Media.BrushMappingMode.Absolute,
            StartPoint = new Windows.Foundation.Point(0, 0),
            EndPoint = new Windows.Foundation.Point(0, 3),
            GradientStops =
            {
                new Microsoft.UI.Xaml.Media.GradientStop { Color = top, Offset = 0.33 },
                new Microsoft.UI.Xaml.Media.GradientStop { Color = rest, Offset = 1 },
            },
        };
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new CardPeer(this);

    // Invoke is what a UI test, a screen reader or the keyboard presses; a plain card has none.
    private sealed class CardPeer(SettingsCard card) : FrameworkElementAutomationPeer(card), IInvokeProvider, IExpandCollapseProvider
    {
        public ExpandCollapseState ExpandCollapseState => card.IsExpanded ? ExpandCollapseState.Expanded : ExpandCollapseState.Collapsed;
        public void Expand() => card.IsExpanded = true;
        public void Collapse() => card.IsExpanded = false;
        public void Changed(bool expanded) => RaisePropertyChangedEvent(ExpandCollapsePatternIdentifiers.ExpandCollapseStateProperty,
            expanded ? ExpandCollapseState.Collapsed : ExpandCollapseState.Expanded, ExpandCollapseState);

        protected override AutomationControlType GetAutomationControlTypeCore() =>
            card.IsClickEnabled ? AutomationControlType.Button : AutomationControlType.Group;

        protected override object? GetPatternCore(PatternInterface pattern) =>
            pattern == PatternInterface.ExpandCollapse && card.IsExpandable ? this
            : pattern == PatternInterface.Invoke && card.IsClickEnabled && !card.IsExpandable ? this : base.GetPatternCore(pattern);

        public void Invoke() => card.Click?.Invoke();
    }

    // An empty second line would still take a line's height and lift the name off centre.
    private void ShowDescription()
    {
        if (_description is not null)
            _description.Visibility = string.IsNullOrEmpty(Description) ? Visibility.Collapsed : Visibility.Visible;
    }

    /// The words a switch shows beside it, as WinUI's own do.
    public static string OnOff(bool on) => on ? L10n.Text("On") : L10n.Text("Off");
}
