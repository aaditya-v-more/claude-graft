using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

internal sealed class DictationPage : UserControl
{
    private readonly DictationController _dictation = App.Instance.Dictation;
    private readonly ToggleSwitch _enabled = new() { Header = L10n.Text("Dictate into any app"), OffContent = L10n.Text("Off"), OnContent = L10n.Text("On") };
    private readonly ToggleSwitch _copies = new() { Header = L10n.Text("Also copy what was said to the clipboard"), OffContent = L10n.Text("Off"), OnContent = L10n.Text("On") };
    private readonly ComboBox _key = new() { Header = L10n.Text("Dictation key") };
    private readonly ComboBox _retention = new() { Header = L10n.Text("History") };
    private readonly Button _showHistory = new() { Content = L10n.Text("Show History…") };
    private readonly TextBlock _howTo = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock _problem = new() { TextWrapping = TextWrapping.Wrap };
    private readonly Button _privacy = new() { Content = L10n.Text("Microphone Privacy Settings") };
    private readonly Button _retry = new() { Content = L10n.Text("Check microphone again") };
    private bool _loading;

    public DictationPage()
    {
        AutomationProperties.SetAutomationId(_enabled, "dictation.enabled");
        AutomationProperties.SetAutomationId(_key, "dictation.key");
        AutomationProperties.SetAutomationId(_copies, "dictation.copies");
        AutomationProperties.SetAutomationId(_retention, "dictation.history");
        AutomationProperties.SetAutomationId(_showHistory, "dictation.history.show");
        AutomationProperties.SetAutomationId(_privacy, "dictation.microphone.settings");
        _key.ItemsSource = DictationKeys.Choices.Select(DictationKeys.Label).ToArray();
        _retention.ItemsSource = DictationHistory.Sizes.Select(n => n == 0 ? L10n.Text("Off") : L10n.Format("Last {0}", n)).ToArray();
        _enabled.Toggled += async (_, _) =>
        {
            if (_loading) return;
            _enabled.IsEnabled = false;
            try { await _dictation.SetEnabled(_enabled.IsOn); }
            finally { _enabled.IsEnabled = true; }
        };
        _copies.Toggled += (_, _) =>
        {
            if (_loading) return;
            App.Settings.DictationCopies = _copies.IsOn;
            App.Settings.Save();
        };
        _key.SelectionChanged += (_, _) =>
        {
            if (_loading || _key.SelectedIndex < 0) return;
            _dictation.SetKey(DictationKeys.Choices[_key.SelectedIndex]);
            Reflect();
        };
        _retention.SelectionChanged += (_, _) =>
        {
            if (!_loading && _retention.SelectedIndex >= 0) _dictation.SetHistory(DictationHistory.Sizes[_retention.SelectedIndex]);
        };
        _showHistory.Click += async (_, _) => await ShowHistory();
        _privacy.Click += async (_, _) => await Windows.System.Launcher.LaunchUriAsync(new Uri("ms-settings:privacy-microphone"));
        _retry.Click += async (_, _) => await _dictation.CheckMicrophone();
        _problem.Foreground = Themed.Brush("SystemFillColorCautionBrush");
        var permission = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        permission.Children.Add(_privacy);
        permission.Children.Add(_retry);
        var body = new StackPanel { Padding = new Thickness(20), Spacing = 14, MaxWidth = 720, HorizontalAlignment = HorizontalAlignment.Left };
        foreach (var control in new UIElement[] { _enabled, _key, _howTo, _problem, permission, _copies, _retention, _showHistory })
            body.Children.Add(control);
        var privacy = new TextBlock
        {
            Text = L10n.Text("Audio goes to Anthropic while you dictate. History keeps only the words on this PC and is off by default."),
            TextWrapping = TextWrapping.Wrap,
            Foreground = Themed.Brush("TextFillColorSecondaryBrush"),
        };
        body.Children.Add(privacy);
        Content = new ScrollViewer { Content = body };
        Loaded += (_, _) => { _dictation.Changed += Reflect; Reflect(); };
        Unloaded += (_, _) => _dictation.Changed -= Reflect;
    }

    private void Reflect()
    {
        _loading = true;
        var key = DictationKeys.Valid(App.Settings.DictationKey);
        _enabled.IsOn = App.Settings.DictationEnabled;
        _copies.IsOn = App.Settings.DictationCopies;
        _key.SelectedIndex = Array.IndexOf(DictationKeys.Choices, key);
        _retention.SelectedIndex = Array.IndexOf(DictationHistory.Sizes.ToArray(), DictationHistory.Capacity(App.Settings.DictationHistory));
        _showHistory.IsEnabled = _dictation.History.Entries.Count > 0 || App.Settings.DictationHistory > 0;
        _howTo.Text = HowTo(key);
        var microphone = _enabled.IsOn && _dictation.NeedsMicrophone;
        var keyboard = _enabled.IsOn && _dictation.NeedsKeyboard;
        _problem.Text = keyboard ? L10n.Text("The dictation shortcut couldn't be registered. Switch dictation off and on to try again.")
            : L10n.Text("The microphone couldn't be opened. Check Windows microphone access.");
        _problem.Visibility = microphone || keyboard ? Visibility.Visible : Visibility.Collapsed;
        if (_privacy.Parent is StackPanel permissions) permissions.Visibility = microphone ? Visibility.Visible : Visibility.Collapsed;
        _loading = false;
    }

    internal static string HowTo(int key) => L10n.Format("Hold {0} to speak. Tap it twice to keep recording, then press it once to finish. Press Esc to discard.",
        DictationKeys.Label(key));

    private async Task ShowHistory()
    {
        var entries = new StackPanel { Spacing = 12 };
        var clear = new Button { Content = L10n.Text("Clear History") };
        AutomationProperties.SetAutomationId(clear, "dictation.history.clear");
        void Draw()
        {
            entries.Children.Clear();
            foreach (var entry in _dictation.History.Entries)
            {
                var row = new StackPanel { Spacing = 5 };
                row.Children.Add(new TextBlock { Text = entry.At.ToLocalTime().ToString("g"), Foreground = Themed.Brush("TextFillColorSecondaryBrush") });
                row.Children.Add(new TextBlock { Text = entry.Words, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
                var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                var copy = new Button { Content = L10n.Text("Copy") };
                copy.Click += (_, _) => DictationController.Copy(entry.Words);
                var remove = new Button { Content = L10n.Text("Remove") };
                remove.Click += (_, _) => { _dictation.History.Remove(entry.Id); Draw(); };
                buttons.Children.Add(copy);
                buttons.Children.Add(remove);
                row.Children.Add(buttons);
                entries.Children.Add(row);
            }
            clear.IsEnabled = _dictation.History.Entries.Count > 0;
            if (!clear.IsEnabled) entries.Children.Add(new TextBlock { Text = L10n.Text("No dictations yet.") });
        }
        clear.Click += (_, _) => _dictation.ClearHistory();
        Draw();
        var body = new StackPanel { Spacing = 12, MinWidth = 320 };
        body.Children.Add(new ScrollViewer { MaxHeight = 370, Content = entries });
        body.Children.Add(clear);
        var dialog = new ContentDialog { Title = L10n.Text("Dictation history"), Content = body, CloseButtonText = L10n.Text("Done") };
        Dialogs.Prepare(dialog, XamlRoot);
        _dictation.Changed += Draw;
        try { await dialog.ShowAsync(); }
        finally { _dictation.Changed -= Draw; Reflect(); }
    }
}
