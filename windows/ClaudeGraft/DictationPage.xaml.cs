using ClaudeGraft.Core;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;

namespace ClaudeGraft;

public sealed partial class DictationPage : Page
{
    private readonly DictationController _dictation = App.Instance.Dictation;
    private bool _loading;

    public DictationPage()
    {
        InitializeComponent();
        NavigationCacheMode = NavigationCacheMode.Required;
        KeyBox.ItemsSource = DictationKeys.Choices.Select(DictationKeys.Label).ToArray();
        Retention.ItemsSource = DictationHistory.Sizes.Select(n => n == 0 ? L10n.Text("Off") : L10n.Format("The last {0}", n)).ToArray();
        Loaded += (_, _) => { _dictation.Changed += Reflect; Reflect(); };
        Unloaded += (_, _) => _dictation.Changed -= Reflect;
    }

    internal static string HowTo(int key) => L10n.Format("Hold {0} to speak. Tap it twice to keep recording, then press it once to finish. Press Esc to discard.",
        DictationKeys.Label(key));

    private async void Enabled_Toggled(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        Enabled.IsEnabled = false;
        try { await _dictation.SetEnabled(Enabled.IsOn); }
        finally { Enabled.IsEnabled = true; }
    }

    private void Copies_Toggled(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        App.Settings.DictationCopies = Copies.IsOn;
        App.Settings.Save();
    }

    private void Key_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || KeyBox.SelectedIndex < 0) return;
        _dictation.SetKey(DictationKeys.Choices[KeyBox.SelectedIndex]);
        Reflect();
    }

    private void Retention_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_loading && Retention.SelectedIndex >= 0) _dictation.SetHistory(DictationHistory.Sizes[Retention.SelectedIndex]);
    }

    private async void Privacy_Click(object sender, RoutedEventArgs e) =>
        await Windows.System.Launcher.LaunchUriAsync(new Uri("ms-settings:privacy-microphone"));

    private async void Retry_Click(object sender, RoutedEventArgs e) => await _dictation.CheckMicrophone();

    private async void ShowHistory_Click(object sender, RoutedEventArgs e) => await ShowHistory();

    private void Reflect()
    {
        _loading = true;
        var key = DictationKeys.Valid(App.Settings.DictationKey);
        var enabled = App.Settings.DictationEnabled;
        Enabled.IsOn = enabled;
        Copies.IsOn = App.Settings.DictationCopies;
        Copies.IsEnabled = KeyBox.IsEnabled = enabled;
        KeyBox.SelectedIndex = Array.IndexOf(DictationKeys.Choices, key);
        var capacity = DictationHistory.Capacity(App.Settings.DictationHistory);
        Retention.SelectedIndex = Array.IndexOf(DictationHistory.Sizes.ToArray(), capacity);
        HistoryRow.Visibility = capacity > 0 ? Visibility.Visible : Visibility.Collapsed;
        HistoryCount.Text = L10n.Format("{0} kept on this PC", _dictation.History.Entries.Count);
        DrawNote(enabled);
        DrawKeys(key);
        _loading = false;
    }

    private void DrawNote(bool enabled)
    {
        NoteRow.Visibility = enabled ? Visibility.Visible : Visibility.Collapsed;
        var microphone = _dictation.NeedsMicrophone;
        var keyboard = _dictation.NeedsKeyboard;
        var problem = keyboard || microphone;
        NoteText.Text = keyboard ? L10n.Text("The dictation shortcut couldn't be registered. Switch dictation off and on to try again.")
            : microphone ? L10n.Text("The microphone couldn't be opened. Check Windows microphone access.")
            : L10n.Text("Hold to speak, tap twice to keep recording");
        NoteText.Foreground = Themed.Brush(problem ? "SystemFillColorCautionBrush" : "TextFillColorSecondaryBrush");
        NoteMore.Text = L10n.Text("Hold the key and speak; let go, and the words are typed where the cursor is. Tap it twice to keep recording until you press it again; Esc discards it. Your voice goes to Anthropic, the way Claude's own dictation sends it, with the login of a Claude here.");
        NoteInfo.Visibility = problem ? Visibility.Collapsed : Visibility.Visible;
        Permission.Visibility = microphone ? Visibility.Visible : Visibility.Collapsed;
    }

    // The pictures name the key as it is set, so they are drawn again whenever it changes.
    private void DrawKeys(int key)
    {
        var label = DictationKeys.Label(key);
        Fill(HoldPicture, Cap(label), new FontIcon { Glyph = "", FontSize = 22, Foreground = Themed.Brush("AccentFillColorDefaultBrush") });
        Fill(TapPicture, Cap(label), Cap(label));
        Fill(EscapePicture, Cap("Esc"));
        AutomationProperties.SetName(HoldStep, $"{L10n.Text("Hold and speak")}. {L10n.Text("Let go, and the words are typed where the cursor is.")}");
        AutomationProperties.SetName(TapStep, $"{L10n.Text("Tap twice")}. {L10n.Text("Keeps recording with your hands free. Press once more to finish.")}");
        AutomationProperties.SetName(EscapeStep, $"{L10n.Text("Escape")}. {L10n.Text("Throws the recording away.")}");
    }

    private static void Fill(StackPanel panel, params UIElement[] items)
    {
        panel.Children.Clear();
        foreach (var item in items) panel.Children.Add(item);
    }

    /// A key as it looks on the keyboard, with the heavier lower edge a key has.
    internal static Border Cap(string legend) => new()
    {
        MinWidth = 46, MinHeight = 40, Padding = new Thickness(8, 0, 8, 0), CornerRadius = new CornerRadius(8),
        BorderThickness = new Thickness(1, 1, 1, 2), VerticalAlignment = VerticalAlignment.Center,
        Background = Themed.Brush("ControlSolidFillColorDefaultBrush"),
        BorderBrush = Themed.Brush("ControlStrongStrokeColorDefaultBrush"),
        Child = new TextBlock { Text = legend, FontSize = 13, FontWeight = FontWeights.Medium, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
    };

    private async Task ShowHistory()
    {
        var entries = new StackPanel { Spacing = 14 };
        var scroller = new ScrollViewer { MaxHeight = 330, Content = entries };
        var none = new TextBlock
        {
            Text = L10n.Text("Nothing has been dictated since History was turned on."), TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 60, 0, 60),
            Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
        };
        AutomationProperties.SetAutomationId(none, "dictation.history.none");
        var dialog = new ContentDialog
        {
            Title = L10n.Text("Dictation history"), CloseButtonText = L10n.Text("Done"), SecondaryButtonText = L10n.Text("Clear History"),
            DefaultButton = ContentDialogButton.Close,
        };
        // Clearing leaves the list open, empty, as the Mac's sheet does.
        dialog.SecondaryButtonClick += (_, args) => { args.Cancel = true; _dictation.ClearHistory(); };
        var body = new Grid { MinWidth = 420 };
        body.Children.Add(scroller);
        body.Children.Add(none);
        dialog.Content = body;
        void Draw()
        {
            entries.Children.Clear();
            var place = 0;
            foreach (var entry in _dictation.History.Entries)
                entries.Children.Add(Row(entry, place++, Draw));
            var empty = _dictation.History.Entries.Count == 0;
            none.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
            scroller.Visibility = empty ? Visibility.Collapsed : Visibility.Visible;
            dialog.IsSecondaryButtonEnabled = !empty;
        }
        Draw();
        Dialogs.Prepare(dialog, XamlRoot);
        _dictation.Changed += Draw;
        try { await dialog.ShowAsync(); }
        finally { _dictation.Changed -= Draw; Reflect(); }
    }

    private UIElement Row(DictationHistory.Entry entry, int place, Action redraw)
    {
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var text = new StackPanel { Spacing = 2 };
        text.Children.Add(new TextBlock { Text = entry.At.ToLocalTime().ToString("g"), Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"], Foreground = Themed.Brush("TextFillColorSecondaryBrush") });
        text.Children.Add(new TextBlock { Text = entry.Words, TextWrapping = TextWrapping.Wrap, MaxLines = 4, TextTrimming = TextTrimming.CharacterEllipsis, IsTextSelectionEnabled = true });
        row.Children.Add(text);
        var copy = IconButton("", L10n.Text("Copy"), $"dictation.history.{place}.copy", () => DictationController.Copy(entry.Words));
        Grid.SetColumn(copy, 1);
        var remove = IconButton("", L10n.Text("Remove"), $"dictation.history.{place}.remove", () => { _dictation.History.Remove(entry.Id); redraw(); });
        Grid.SetColumn(remove, 2);
        row.Children.Add(copy);
        row.Children.Add(remove);
        return row;
    }

    private static Button IconButton(string glyph, string name, string id, Action click)
    {
        var button = new Button { Content = new FontIcon { Glyph = glyph, FontSize = 14 }, Padding = new Thickness(6), VerticalAlignment = VerticalAlignment.Top,
            Style = (Style)Application.Current.Resources["SubtleButtonStyle"] };
        ToolTipService.SetToolTip(button, name);
        AutomationProperties.SetName(button, name);
        AutomationProperties.SetAutomationId(button, id);
        button.Click += (_, _) => click();
        return button;
    }
}
