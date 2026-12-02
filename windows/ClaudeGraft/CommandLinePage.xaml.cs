using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;

namespace ClaudeGraft;

public sealed partial class CommandLinePage : Page
{
    public Action? ChangeOrder { get; set; }
    internal MainPage? Manager { get; set; }

    public CommandLinePage()
    {
        InitializeComponent();
        NavigationCacheMode = NavigationCacheMode.Required;
        SharingExplanation.Text = ExternalBorrowerView.Explanation;
        Loaded += (_, _) =>
        {
            App.SharingChanged += Draw;
            App.Sharing.AskAbout(UsageSharing.CliKey);
            Draw();
            App.Instance.SyncSharingSoon();
        };
        Unloaded += (_, _) => App.SharingChanged -= Draw;
    }

    private void ChangeOrder_Click(object sender, RoutedEventArgs e) => ChangeOrder?.Invoke();

    private void Draw()
    {
        var sharing = UsageSharing.Load();
        var result = App.SharingResult;
        var lenders = sharing.Lenders.GetValueOrDefault(UsageSharing.CliKey) ?? [];
        LoginText.Text = ExternalBorrowerView.LoginLine(UsageSharing.CliKey);
        OrderText.Text = sharing.Order.Count > 0 ? L10n.Text("My order: the first account in the list with room answers")
            : L10n.Text("By weekly reset: the account whose week starts again soonest answers");
        DrawState(lenders.Count, result);

        var own = ExternalBorrowerView.OwnOf(UsageSharing.CliKey);
        var accounts = PoolAccounts.Load();
        Lenders.Children.Clear();
        foreach (var (key, index) in lenders.Select((k, i) => (k, i)))
        {
            var state = SharingText.Condition(key, result, ExternalBorrowerView.IsOwn(key, own), DateTimeOffset.UtcNow);
            var troubled = SharingText.Troubled(key, result, ExternalBorrowerView.IsOwn(key, own), DateTimeOffset.UtcNow);
            Lenders.Children.Add(LenderRow(key, index, accounts,
                state.Length == 0 ? L10n.Text("Checking its login…") : char.ToUpper(state[0]) + state[1..], troubled));
        }
        NoLenders.Visibility = lenders.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        AddLenderText.Text = lenders.Count == 0 ? L10n.Text("Add an Account") : L10n.Text("Add Another Account");
        AutomationProperties.SetName(AddLender, AddLenderText.Text);
        RouteNote.Text = ExternalBorrowerView.RouteText(UsageSharing.CliKey, result);
        RouteNote.Visibility = lenders.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    /// Sharing at the right of the login, in the words and colours of the Mac's.
    private void DrawState(int lenders, SharedUsage.Result? result)
    {
        var (text, brush) = lenders == 0 ? (L10n.Text("Not sharing"), "TextFillColorTertiaryBrush")
            : result?.CommandLine?.Route switch
            {
                CommandLineEnvironment.Route.On => (L10n.Text("Sharing"), "SystemFillColorSuccessBrush"),
                CommandLineEnvironment.Route.Waiting => (L10n.Text("Starting"), "SystemFillColorCautionBrush"),
                CommandLineEnvironment.Route.Conflict or CommandLineEnvironment.Route.Unreadable => (L10n.Text("Not shared"), "SystemFillColorCautionBrush"),
                _ => ((string?)null, "TextFillColorTertiaryBrush"),
            };
        StateRow.Visibility = text is null ? Visibility.Collapsed : Visibility.Visible;
        StateText.Text = text ?? "";
        StateDot.Fill = Themed.Brush(brush);
        AutomationProperties.SetName(StateRow, L10n.Format("Shared usage, {0}", text ?? ""));
    }

    private UIElement LenderRow(string key, int index, IReadOnlyList<PoolAccount> accounts, string state, bool troubled)
    {
        var name = App.SharingName(key);
        var row = new Grid { ColumnSpacing = 10, Padding = new Thickness(0, 10, 0, 10),
            BorderThickness = new Thickness(0, index == 0 ? 0 : 1, 0, 0), BorderBrush = Themed.Brush("DividerStrokeColorDefaultBrush") };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var who = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        var icon = new Image { Source = MainPage.PresetIcon(MainPage.PresetOf(key, accounts)), Width = 16, Height = 16, VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetAccessibilityView(icon, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        who.Children.Add(icon);
        who.Children.Add(new TextBlock { Text = name, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        AutomationProperties.SetName(who, $"{name}, {state}");
        AutomationProperties.SetAutomationId(who, Spoken.Id("command-line", key, "lender"));
        row.Children.Add(who);
        var condition = new TextBlock
        {
            Text = state, Margin = new Thickness(10, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = Themed.Brush(troubled ? "SystemFillColorCautionBrush" : "TextFillColorSecondaryBrush"),
        };
        AutomationProperties.SetAccessibilityView(condition, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        Grid.SetColumn(condition, 1);
        row.Children.Add(condition);
        var remove = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 14 }, Padding = new Thickness(4),
            Style = (Style)Application.Current.Resources["SubtleButtonStyle"],
        };
        ToolTipService.SetToolTip(remove, L10n.Text("Stop drawing on this account"));
        AutomationProperties.SetName(remove, L10n.Format("Stop drawing on {0}", name));
        AutomationProperties.SetAutomationId(remove, Spoken.Id("command-line", key, "lender.remove"));
        remove.Click += (_, _) => RemoveLender(key);
        Grid.SetColumn(remove, 2);
        row.Children.Add(remove);
        return row;
    }

    private async void RemoveLender(string key)
    {
        try
        {
            var next = SharedChats.SetLender(UsageSharing.Load(), UsageSharing.CliKey, key, false);
            next.Save();
            PoolAccounts.ForgetUnused(next);
        }
        catch (IOException ex)
        {
            var dialog = new ContentDialog { Title = L10n.Text("Shared usage was left as it was"), Content = ex.Message, CloseButtonText = L10n.Text("OK") };
            Dialogs.Prepare(dialog, XamlRoot);
            await dialog.ShowAsync();
            return;
        }
        Draw();
        App.Instance.SyncSharingSoon();
    }

    private void LenderMenu_Opening(object sender, object e) =>
        ExternalBorrowerView.BuildMenu(LenderMenu, UsageSharing.CliKey, "command-line", Manager, Draw);
}
