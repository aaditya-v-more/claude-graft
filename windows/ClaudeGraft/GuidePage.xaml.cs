using ClaudeGraft.Core;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;

namespace ClaudeGraft;

public sealed partial class GuidePage : Page
{
    private static readonly Color Orange = Color.FromArgb(255, 255, 149, 0), Blue = Color.FromArgb(255, 0, 122, 255),
        Green = Color.FromArgb(255, 52, 199, 89), Gray = Color.FromArgb(255, 142, 142, 147), Red = Color.FromArgb(255, 255, 59, 48);

    // The Mac's six subjects, in its order, each with the glyph of its chip.
    private static (string Id, string Title, string Short, string Glyph)[] Subjects() =>
    [
        ("claudes", L10n.Text("A Claude for every account"), L10n.Text("Claudes"), ""),
        ("sharing", L10n.Text("Shared usage"), L10n.Text("Shared usage"), ""),
        ("accounts", L10n.Text("Accounts and sessions"), L10n.Text("Accounts"), ""),
        ("menuBar", L10n.Text("The taskbar and tray"), L10n.Text("Taskbar & Tray"), ""),
        ("everyAccount", L10n.Text("Artifacts, projects and chats"), L10n.Text("Every account"), ""),
        ("dictation", L10n.Text("Dictation"), L10n.Text("Dictation"), ""),
    ];

    private int _topic;

    // Read as the topic is chosen, since the dictation key can change while the page is kept.
    private string[][] Steps() => [
        [L10n.Text("Choose New Shortcut in the sidebar and give the profile a name."),
         L10n.Text("Open the shortcut and sign in to another account."),
         L10n.Text("It stays signed in, and runs beside your other Claudes, so switching accounts never means signing out."),
         L10n.Text("A new Claude keeps chats of its own. Under Chats you can have it read another Claude’s Code tab chats instead.")],
        [L10n.Text("Open a Claude’s page and look for Shared usage. Add another of your Claudes, or sign in to another account."),
         L10n.Text("Sharing starts the next time that Claude opens, so close it and open it again once."),
         L10n.Text("When its own account nears the five-hour or weekly limit, the Code tab carries on with the next account’s allowance."),
         L10n.Text("Only the answers come from the other account. Your chats, files and connectors stay where they are.")],
        [L10n.Text("Open Accounts to see usage, reset times and the Claudes that draw on an account."),
         L10n.Text("Start Session opens an account’s five-hour window with one short message, so it is counting before you need it."),
         L10n.Text("Auto-start does that by itself each time the window closes. It is off until you switch it on, one account at a time."),
         L10n.Text("Order of use decides which account is turned to next. Left alone, the one whose week ends soonest goes first.")],
        [L10n.Text("Choose the tray icon to see usage. Open Conversations to see which account answered a conversation."),
         L10n.Text("In Settings, turn on Show usage on the taskbar to see the Claude in front and its usage.")],
        [L10n.Text("Open Artifacts and press Sign In…. The one sign-in serves Artifacts, Projects and Search Chats alike."),
         L10n.Text("Add Account… signs in to a second address. Each page then shows every account’s work in one list."),
         L10n.Text("Search Chats looks through the chats of all of them at once. Open takes you to the one you pick."),
         L10n.Text("An address in several organizations chooses which one is shown, from its name at the top of the page.")],
        [L10n.Text("Open Dictation in the sidebar and turn on Dictate into any app."),
         DictationPage.HowTo(DictationKeys.Valid(App.Settings.DictationKey)),
         L10n.Text("Dictation types what you said where the cursor is. Turn on History if you want to keep the words.")]
    ];

    public GuidePage()
    {
        InitializeComponent();
        NavigationCacheMode = NavigationCacheMode.Required;
        // Chips and pictures hold colours of the mode they were drawn in, so a change of mode draws them again.
        ActualThemeChanged += (_, _) => Draw();
        Loaded += (_, _) => Draw();
        Draw();
    }

    private void Draw()
    {
        Topics.Children.Clear();
        for (var i = 0; i < Subjects().Length; i++)
        {
            var chip = Chip(i);
            Grid.SetRow(chip, i / 3);
            Grid.SetColumn(chip, i % 3);
            Topics.Children.Add(chip);
        }

        TopicTitle.Text = Subjects()[_topic].Title;
        Body.Children.Clear();
        var picture = new Grid { Height = 92, CornerRadius = new CornerRadius(10), Background = Tint(0.04), Margin = new Thickness(0, 10, 0, 10) };
        picture.Children.Add(Picture(Subjects()[_topic].Id));
        AutomationProperties.SetAccessibilityView(picture, AccessibilityView.Raw);
        Body.Children.Add(picture);
        foreach (var (step, number) in Steps()[_topic].Select((s, i) => (s, i + 1))) Body.Children.Add(StepRow(step, number));
    }

    private ToggleButton Chip(int index)
    {
        var (id, title, name, glyph) = Subjects()[index];
        var on = index == _topic;
        var accent = ((SolidColorBrush)Themed.Brush("AccentFillColorDefaultBrush")).Color;
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        content.Children.Add(new FontIcon { Glyph = glyph, FontSize = 13, VerticalAlignment = VerticalAlignment.Center });
        content.Children.Add(new TextBlock { Text = name, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center });
        var chip = new ToggleButton
        {
            Content = content, IsChecked = on, Padding = new Thickness(10, 8, 10, 8), MinHeight = 0, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Center,
            CornerRadius = new CornerRadius(16), BorderThickness = new Thickness(1),
            Background = on ? new SolidColorBrush(accent) { Opacity = 0.2 } : Tint(0.06),
            BorderBrush = on ? new SolidColorBrush(accent) { Opacity = 0.7 } : new SolidColorBrush(Colors.Transparent),
            Foreground = Themed.Brush("TextFillColorPrimaryBrush"),
            Style = (Style)Resources["ChipStyle"],
        };
        ToolTipService.SetToolTip(chip, title);
        AutomationProperties.SetAutomationId(chip, "guide.topic." + id);
        AutomationProperties.SetName(chip, title);
        chip.Click += (_, _) =>
        {
            _topic = index;
            Draw();
        };
        return chip;
    }

    private static UIElement StepRow(string text, int number)
    {
        var row = new Grid { ColumnSpacing = 10, Padding = new Thickness(0, 10, 0, 10), BorderThickness = new Thickness(0, 1, 0, 0),
            BorderBrush = Themed.Brush("DividerStrokeColorDefaultBrush") };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var badge = new Grid { Width = 18, Height = 18, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 1, 0, 0) };
        badge.Children.Add(new Ellipse { Fill = Themed.Brush("AccentFillColorDefaultBrush") });
        badge.Children.Add(new TextBlock { Text = number.ToString(), FontSize = 11, FontWeight = FontWeights.Bold,
            Foreground = Themed.Brush("TextOnAccentFillColorPrimaryBrush"), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center });
        AutomationProperties.SetAccessibilityView(badge, AccessibilityView.Raw);
        var words = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap };
        Grid.SetColumn(words, 1);
        row.Children.Add(badge);
        row.Children.Add(words);
        AutomationProperties.SetAutomationId(row, "guide.step." + number);
        AutomationProperties.SetName(row, text);
        return row;
    }

    private static SolidColorBrush Tint(double opacity) =>
        new(((SolidColorBrush)Themed.Brush("TextFillColorPrimaryBrush")).Color) { Opacity = opacity };

    private static SolidColorBrush Paint(Color colour) => new(colour);

    private static FrameworkElement Picture(string subject)
    {
        var picture = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        void Add(FrameworkElement item, double before = 0)
        {
            item.Margin = new Thickness(before, 0, 0, 0);
            picture.Children.Add(item);
        }

        switch (subject)
        {
            case "claudes":
                Add(Tile(Orange, ""));
                Add(Tile(Blue, ""), 22);
                Add(Tile(Green, ""), 22);
                Add(PlusCircle(), 22);
                break;
            case "sharing":
                Add(Tile(Orange, ""));
                Add(Arrow(), 14);
                Add(Column(8, Meter(Orange, 0.96, false), Meter(Blue, 0.4, true), Meter(Green, 0.1, false)), 14);
                break;
            case "accounts":
                Add(Column(9, AccountRow(Orange, 0.7, true), AccountRow(Blue, 0.35, false), AccountRow(Green, 0.1, true)));
                break;
            case "menuBar":
                Add(Taskbar());
                break;
            case "everyAccount":
                var accounts = Column(6, new Ellipse { Width = 16, Height = 16, Fill = Paint(Orange) }, new Ellipse { Width = 16, Height = 16, Fill = Paint(Blue) });
                Add(accounts);
                Add(Arrow(), 18);
                Add(Tile(Gray, ""), 18);
                Add(Tile(Gray, ""), 18);
                Add(Tile(Gray, ""), 18);
                break;
            default:
                Add(DictationPage.Cap(DictationKeys.Label(DictationKeys.Valid(App.Settings.DictationKey))));
                Add(Arrow(), 14);
                var heard = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                heard.Children.Add(Wave());
                heard.Children.Add(Bar(Tint(0.5), 1, 70));
                Add(new Border { Child = heard, Padding = new Thickness(12, 8, 12, 8), CornerRadius = new CornerRadius(16),
                    Background = Themed.Brush("CardBackgroundFillColorSecondaryBrush"), BorderBrush = Tint(0.15), BorderThickness = new Thickness(1),
                    VerticalAlignment = VerticalAlignment.Center }, 14);
                Add(Arrow(), 14);
                var typed = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
                typed.Children.Add(Bar(Tint(0.5), 1, 54));
                typed.Children.Add(new Rectangle { Width = 2, Height = 12, Fill = Themed.Brush("AccentFillColorDefaultBrush") });
                Add(new Border { Child = Column(5, Bar(Tint(0.5), 1, 90), typed), Padding = new Thickness(10), CornerRadius = new CornerRadius(6),
                    Background = Themed.Brush("ControlFillColorDefaultBrush"), BorderBrush = Tint(0.12), BorderThickness = new Thickness(1),
                    VerticalAlignment = VerticalAlignment.Center }, 14);
                break;
        }
        return picture;
    }

    /// A Windows 11 taskbar: Start and apps, then Graft's usage strip and the tray with its own icon lit.
    private static Border Taskbar()
    {
        var accent = ((SolidColorBrush)Themed.Brush("AccentFillColorDefaultBrush")).Color;
        var bar = new Grid { Width = 440, Height = 40, ColumnSpacing = 14 };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var apps = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 0, 0) };
        var start = new Grid { Width = 16, Height = 16, RowSpacing = 2, ColumnSpacing = 2 };
        for (var i = 0; i < 2; i++)
        {
            start.RowDefinitions.Add(new RowDefinition());
            start.ColumnDefinitions.Add(new ColumnDefinition());
        }
        for (var i = 0; i < 4; i++)
        {
            var pane = new Rectangle { Fill = Paint(Blue) };
            Grid.SetRow(pane, i / 2);
            Grid.SetColumn(pane, i % 2);
            start.Children.Add(pane);
        }
        apps.Children.Add(start);
        foreach (var shade in new[] { 0.35, 0.25, 0.25 })
            apps.Children.Add(new Border { Width = 20, Height = 20, CornerRadius = new CornerRadius(5), Background = Tint(shade) });

        // The strip as TaskbarStrip draws it: the accounts, the answering one ringed, the usage and the title running past.
        var strip = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        strip.Children.Add(Dot(Orange, true));
        strip.Children.Add(Dot(Blue, false));
        strip.Children.Add(Bar(Tint(0.7), 0.4, 30));
        strip.Children.Add(Bar(Tint(0.35), 1, 44));
        strip.Children.Add(new Ellipse { Width = 7, Height = 7, Fill = Paint(Green), VerticalAlignment = VerticalAlignment.Center });

        var tray = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
        tray.Children.Add(Symbol("", 10));
        var graft = new Border { Width = 24, Height = 24, CornerRadius = new CornerRadius(5), Background = new SolidColorBrush(accent) { Opacity = 0.2 },
            BorderBrush = new SolidColorBrush(accent) { Opacity = 0.7 }, BorderThickness = new Thickness(1),
            Child = new Ellipse { Width = 12, Height = 12, Fill = Paint(Orange) } };
        tray.Children.Add(graft);
        foreach (var glyph in new[] { "", "", "" }) tray.Children.Add(Symbol(glyph, 12));
        tray.Children.Add(Column(3, Bar(Tint(0.6), 1, 28), Bar(Tint(0.4), 1, 22)));

        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        right.Children.Add(strip);
        right.Children.Add(tray);
        Grid.SetColumn(right, 2);
        bar.Children.Add(apps);
        bar.Children.Add(right);
        return new Border { Child = bar, CornerRadius = new CornerRadius(8), Background = Tint(0.1), BorderBrush = Tint(0.15), BorderThickness = new Thickness(1) };
    }

    private static Grid Dot(Color colour, bool answering)
    {
        var dot = new Grid { Width = 14, Height = 14, VerticalAlignment = VerticalAlignment.Center };
        dot.Children.Add(new Ellipse { Fill = Paint(colour) });
        if (answering)
            dot.Children.Add(new Ellipse { Width = 20, Height = 20, Stroke = Paint(Red), StrokeThickness = 2,
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center });
        return dot;
    }

    private static StackPanel Column(double spacing, params UIElement[] items)
    {
        var column = new StackPanel { Spacing = spacing, VerticalAlignment = VerticalAlignment.Center };
        foreach (var item in items) column.Children.Add(item);
        return column;
    }

    private static FontIcon Symbol(string glyph, double size) =>
        new() { Glyph = glyph, FontSize = size, VerticalAlignment = VerticalAlignment.Center, Foreground = Themed.Brush("TextFillColorPrimaryBrush") };

    private static FontIcon Arrow() =>
        new() { Glyph = "", FontSize = 16, VerticalAlignment = VerticalAlignment.Center, Foreground = Themed.Brush("TextFillColorSecondaryBrush") };

    /// An app icon: a rounded square a little lighter at the top.
    private static Border Tile(Color colour, string glyph)
    {
        var top = Color.FromArgb(255, (byte)(colour.R + (255 - colour.R) / 8), (byte)(colour.G + (255 - colour.G) / 8), (byte)(colour.B + (255 - colour.B) / 8));
        return new Border
        {
            Width = 56, Height = 56, CornerRadius = new CornerRadius(13), VerticalAlignment = VerticalAlignment.Center,
            Background = new LinearGradientBrush
            {
                StartPoint = new Windows.Foundation.Point(0.5, 0), EndPoint = new Windows.Foundation.Point(0.5, 1),
                GradientStops = { new GradientStop { Color = top, Offset = 0 }, new GradientStop { Color = colour, Offset = 1 } },
            },
            Child = new FontIcon { Glyph = glyph, FontSize = 22, Foreground = Paint(Colors.White),
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
        };
    }

    private static Grid PlusCircle()
    {
        var circle = new Grid { Width = 26, Height = 26, VerticalAlignment = VerticalAlignment.Center };
        circle.Children.Add(new Ellipse { Stroke = Themed.Brush("TextFillColorSecondaryBrush"), StrokeThickness = 1.5 });
        circle.Children.Add(new FontIcon { Glyph = "", FontSize = 12, Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center });
        return circle;
    }

    private static Grid PlayCircle(bool filled)
    {
        var circle = new Grid { Width = 18, Height = 18, VerticalAlignment = VerticalAlignment.Center };
        var ink = Themed.Brush(filled ? "TextOnAccentFillColorPrimaryBrush" : "TextFillColorSecondaryBrush");
        circle.Children.Add(filled ? new Ellipse { Fill = Themed.Brush("AccentFillColorDefaultBrush") } : new Ellipse { Stroke = ink, StrokeThickness = 1.5 });
        circle.Children.Add(new FontIcon { Glyph = "", FontSize = 8, Foreground = ink,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center });
        return circle;
    }

    private static StackPanel AccountRow(Color colour, double used, bool counting)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        row.Children.Add(Meter(colour, used, false));
        row.Children.Add(PlayCircle(counting));
        return row;
    }

    /// An account and how much of its allowance is gone; the red ring marks the one answering.
    private static StackPanel Meter(Color colour, double used, bool answering)
    {
        var meter = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7 };
        meter.Children.Add(Dot(colour, answering));
        meter.Children.Add(Bar(Paint(used > 0.9 ? Red : colour), used, 110));
        return meter;
    }

    private static Grid Bar(Brush fill, double filled, double width)
    {
        var bar = new Grid { Width = width, Height = 6, VerticalAlignment = VerticalAlignment.Center };
        bar.Children.Add(new Border { CornerRadius = new CornerRadius(3), Background = Tint(0.12) });
        bar.Children.Add(new Border { CornerRadius = new CornerRadius(3), Background = fill, Width = width * filled, HorizontalAlignment = HorizontalAlignment.Left });
        return bar;
    }

    private static StackPanel Wave()
    {
        var wave = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        foreach (var height in new double[] { 6, 12, 18, 10, 14, 6 })
            wave.Children.Add(new Border { Width = 2.5, Height = height, CornerRadius = new CornerRadius(1.25), Background = Themed.Brush("AccentFillColorDefaultBrush") });
        return wave;
    }
}
