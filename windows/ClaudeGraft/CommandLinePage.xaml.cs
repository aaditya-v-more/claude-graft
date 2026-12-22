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

    private readonly string _key;
    private readonly string _id;

    public CommandLinePage() : this(UsageSharing.CliKey) { }

    // Pi is the same page with its own words; a code-built copy of it drifted from the Mac's.
    internal CommandLinePage(string key)
    {
        _key = key;
        _id = key == UsageSharing.PiKey ? "pi" : "command-line";
        InitializeComponent();
        NavigationCacheMode = NavigationCacheMode.Required;
        SharingExplanation.Text = key == UsageSharing.PiKey ? PiExplanation : ExternalBorrowerView.Explanation;
        AutomationProperties.SetName(OwnSwitch, Spoken.UsesOwn(App.SharingName(key)));
        if (key == UsageSharing.PiKey) ForPi();
        Loaded += (_, _) =>
        {
            App.SharingChanged += Draw;
            App.Sharing.AskAbout(_key);
            ShowAuthNote();
            Draw();
            App.Instance.SyncSharingSoon();
        };
        Unloaded += (_, _) => App.SharingChanged -= Draw;
    }

    private static string PiExplanation => L10n.Text("Pi can be answered by the accounts added here. A new conversation goes to the first that has room, in the order set under Accounts, and by default stays on that account until it has no room left.")
        + "\n\n" + L10n.Text("Graft puts claude-graft.ts in the extensions folder of Pi's agent folder and takes it out when this list is empty. Pi sessions started before a change keep what they started with, and go straight to Anthropic whenever the relay is not running.");

    private void ForPi()
    {
        TitleIcon.FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Segoe UI Variable");
        TitleIcon.Glyph = "π";
        TitleIcon.FontSize = 18;
        TitleText.Text = L10n.Text("Pi");
        AboutText.Text = L10n.Text("Pi keeps its own Anthropic login, made with /login inside Pi. Graft reads it only to know Pi's requests and whose login it is, and never signs Pi in or out.");
        var about = L10n.Text("About Pi");
        AutomationProperties.SetName(AboutButton, about);
        ToolTipService.SetToolTip(AboutButton, about);
        AutomationProperties.SetAutomationId(AboutButton, "pi-info");
        AutomationProperties.SetAutomationId(LoginPanel, "pi.login");
        AutomationProperties.SetAutomationId(StateRow, "pi.state");
        AutomationProperties.SetAutomationId(SharingAbout, "pi.sharing.about");
        AutomationProperties.SetAutomationId(TermsButton, "pi.sharing.terms");
        AutomationProperties.SetAutomationId(AddLender, "pi.sharing.lender");
        AutomationProperties.SetAutomationId(OwnInfo, "pi.sharing.ownInfo");
        AutomationProperties.SetAutomationId(OwnSwitch, "pi.sharing.own");
        AutomationProperties.SetAutomationId(RouteNote, "pi.sharing.status");
        AutomationProperties.SetAutomationId(OrderPanel, "pi.order");
        AutomationProperties.SetAutomationId(ChangeButton, "pi.order.change");
        AutomationProperties.SetAutomationId(SessionsNote, "pi.sessions");
        SessionsNote.Text = L10n.Text("New Pi sessions use these accounts as they start; one already running keeps what it started with, and goes straight to Anthropic whenever the relay is not running.");
        AuthCommand.Text = PiHarness.AuthCommand;
    }

    // Read as the page opens and on Check Again, not on every redraw.
    private void ShowAuthNote() =>
        AuthNote.Visibility = _key == UsageSharing.PiKey && !PiHarness.HasAuth(PiHarness.AgentDirectory) ? Visibility.Visible : Visibility.Collapsed;

    private void CopyAuth_Click(object sender, RoutedEventArgs e)
    {
        var package = new Windows.ApplicationModel.DataTransfer.DataPackage();
        package.SetText(PiHarness.AuthCommand);
        Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(package);
    }

    private void CheckAgain_Click(object sender, RoutedEventArgs e)
    {
        ShowAuthNote();
        App.Instance.SyncSharingSoon();
    }

    private void ChangeOrder_Click(object sender, RoutedEventArgs e) => ChangeOrder?.Invoke();

    private void OwnSwitch_Toggled(object sender, RoutedEventArgs e)
    {
        OwnWord.Text = SettingsCard.OnOff(OwnSwitch.IsOn);
        if (KeepWarmSwitch.ToSave(OwnSwitch.IsOn, UsageSharing.Load().UsesOwn(_key)) is not bool on) return;
        Manager?.SetUsesOwn(_key, on);
        Draw();
    }

    private void Draw()
    {
        var sharing = UsageSharing.Load();
        var result = App.SharingResult;
        var lenders = sharing.Lenders.GetValueOrDefault(_key) ?? [];
        LoginText.Text = ExternalBorrowerView.LoginLine(_key);
        OrderText.Text = sharing.Order.Count > 0 ? L10n.Text("My order: the first account in the list with room answers")
            : L10n.Text("By weekly reset: the account whose week starts again soonest answers");
        DrawState(lenders.Count, result);

        var own = ExternalBorrowerView.OwnOf(_key);
        var accounts = PoolAccounts.Load();
        Lenders.Children.Clear();
        var stuck = 0;
        foreach (var (key, index) in lenders.Select((k, i) => (k, i)))
        {
            var state = SharingText.Condition(key, result, ExternalBorrowerView.IsOwn(key, own), DateTimeOffset.UtcNow);
            var troubled = SharingText.Troubled(key, result, ExternalBorrowerView.IsOwn(key, own), DateTimeOffset.UtcNow);
            if (troubled) stuck++;
            Lenders.Children.Add(LenderRow(key, index, accounts,
                state.Length == 0 ? L10n.Text("Checking its login…") : char.ToUpper(state[0]) + state[1..], troubled));
        }
        NoLenders.Visibility = lenders.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        AddLenderText.Text = lenders.Count == 0 ? L10n.Text("Add an Account") : L10n.Text("Add Another Account");
        AutomationProperties.SetName(AddLender, AddLenderText.Text);
        var usesOwn = sharing.UsesOwn(_key);
        OwnAccount.Visibility = lenders.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        OwnSwitch.IsOn = usesOwn;
        OwnWord.Text = SettingsCard.OnOff(usesOwn);
        var nobody = !usesOwn && stuck == lenders.Count;
        RouteNote.Text = nobody ? SharingText.Nobody : ExternalBorrowerView.RouteText(_key, result);
        RouteNote.Foreground = Themed.Brush(nobody ? "SystemFillColorCautionBrush" : "TextFillColorSecondaryBrush");
        RouteNote.Visibility = lenders.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    /// Sharing at the right of the login, in the words and colours of the Mac's.
    private void DrawState(int lenders, SharedUsage.Result? result)
    {
        var (text, brush) = lenders == 0 ? (L10n.Text("Not sharing"), "TextFillColorTertiaryBrush")
            : _key == UsageSharing.PiKey ? result?.Pi switch
            {
                PiHarness.Route.On => (L10n.Text("Sharing"), "SystemFillColorSuccessBrush"),
                PiHarness.Route.Waiting => (L10n.Text("Starting"), "SystemFillColorCautionBrush"),
                PiHarness.Route.NeedsAuth or PiHarness.Route.Unwritable => (L10n.Text("Not shared"), "SystemFillColorCautionBrush"),
                _ => ((string?)null, "TextFillColorTertiaryBrush"),
            }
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
        AutomationProperties.SetAutomationId(who, Spoken.Id(_id, key, "lender"));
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
        AutomationProperties.SetAutomationId(remove, Spoken.Id(_id, key, "lender.remove"));
        remove.Click += async (_, _) =>
        {
            if (Manager is null) return;
            await Manager.ChangeLender(_key, key, false);
            Draw();
        };
        Grid.SetColumn(remove, 2);
        row.Children.Add(remove);
        row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var details = SharingDetails.Read(key, accounts.FirstOrDefault(a => a.Id == key));
        var panel = SharingDetails.Lender(details.Activity, Spoken.Id(_id, key, "lender"));
        Grid.SetRow(panel, 1);
        Grid.SetColumnSpan(panel, 3);
        row.Children.Add(panel);
        return row;
    }

    private void LenderMenu_Opening(object sender, object e) =>
        ExternalBorrowerView.BuildMenu(LenderMenu, _key, _id, Manager, Draw);
}
