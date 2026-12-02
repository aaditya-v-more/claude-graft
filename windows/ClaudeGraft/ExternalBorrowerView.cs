using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace ClaudeGraft;

internal sealed class ExternalBorrowerView : UserControl
{
    public static string Explanation => L10n.Text("Model requests can be answered by the accounts chosen here. Each conversation stays on its answering account while that account has room. A request answered by another account carries the conversation to that account.");

    internal MainPage? Manager { get; set; }
    public Action? ChangeOrder { get; set; }
    private readonly string _key, _id;
    private readonly TextBlock _login = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock _route = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock _order = new();
    private readonly StackPanel _lenders = new() { Spacing = 8 };

    public ExternalBorrowerView(string key, string id)
    {
        _key = key;
        _id = id;
        var body = new StackPanel { Padding = new Thickness(20), Spacing = 12, MaxWidth = 720, HorizontalAlignment = HorizontalAlignment.Left };
        AutomationProperties.SetAutomationId(_login, id + ".login");
        AutomationProperties.SetAutomationId(_route, id + ".sharing.status");
        body.Children.Add(new TextBlock
        {
            Text = key == UsageSharing.PiKey
                ? L10n.Text("New Pi sessions draw on the accounts you choose here. Sessions already running keep their current connection.")
                : L10n.Text("Share Claude Code usage in terminals, editors, and apps that start Claude Code. Restart a session to pick up changes."),
            TextWrapping = TextWrapping.Wrap,
        });
        body.Children.Add(_login);
        var menu = new MenuFlyout();
        menu.Opening += (_, _) => BuildMenu(menu);
        var add = new DropDownButton { Content = L10n.Text("Add Account"), Flyout = menu };
        AutomationProperties.SetAutomationId(add, id + ".sharing.lender");
        body.Children.Add(add);
        body.Children.Add(_route);
        body.Children.Add(_lenders);
        body.Children.Add(new TextBlock { Text = L10n.Text("Order of use"), FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        body.Children.Add(_order);
        var change = new Button { Content = L10n.Text("Change Order…") };
        change.Click += (_, _) => ChangeOrder?.Invoke();
        AutomationProperties.SetAutomationId(change, id + ".order.change");
        body.Children.Add(change);
        Content = new ScrollViewer { Content = body };
        Loaded += (_, _) =>
        {
            App.SharingChanged += Draw;
            App.Sharing.AskAbout(_key);
            Draw();
            App.Instance.SyncSharingSoon();
        };
        Unloaded += (_, _) => App.SharingChanged -= Draw;
    }

    private BorrowerAccount? Own => OwnOf(_key);

    internal static BorrowerAccount? OwnOf(string key) => App.SharingResult?.Borrowers.GetValueOrDefault(key)?.Account
        ?? (key == UsageSharing.CliKey ? BorrowerAccount.CommandLine() : null);

    /// Who the login belongs to, or why there is none.
    internal static string LoginLine(string key)
    {
        var borrower = App.SharingResult?.Borrowers.GetValueOrDefault(key);
        var own = OwnOf(key);
        return borrower?.State switch
        {
            SharedUsage.Lending.SignedOut => key == UsageSharing.PiKey ? L10n.Text("Not signed in. Run Pi and use /login to sign in with Anthropic.")
                : L10n.Text("Not signed in. Run claude in a terminal and sign in first."),
            SharedUsage.Lending.Unreadable => L10n.Text("The login could not be read."),
            _ when own?.Email is { } email => own.OrganizationName is { } org && !org.Contains(email, StringComparison.OrdinalIgnoreCase)
                ? L10n.Format("Signed in as {0} · {1}", email, org) : L10n.Format("Signed in as {0}", email),
            _ when borrower is not null || own is not null => L10n.Text("Signed in"),
            _ => L10n.Text("Checking its login…"),
        };
    }

    private void Draw()
    {
        var sharing = UsageSharing.Load();
        var result = App.SharingResult;
        var own = Own;
        _login.Text = LoginLine(_key);
        var lenders = sharing.Lenders.GetValueOrDefault(_key) ?? [];
        _route.Text = lenders.Count == 0 ? L10n.Text("Shared usage: off")
            : RouteText(_key, result);
        _order.Text = sharing.Order.Count > 0 ? L10n.Text("My order") : L10n.Text("By weekly reset");
        _lenders.Children.Clear();
        foreach (var key in lenders)
        {
            var name = App.SharingName(key);
            var label = SharingText.Condition(key, result, IsOwn(key, own), DateTimeOffset.UtcNow);
            _lenders.Children.Add(new TextBlock
            {
                Text = string.IsNullOrEmpty(label) ? name : name + " · " + label,
                TextWrapping = TextWrapping.Wrap,
            });
        }
    }

    internal static string RouteText(string key, SharedUsage.Result? result)
    {
        if (key == UsageSharing.PiKey)
            return result?.Pi switch
            {
                PiHarness.Route.NeedsAuth => L10n.Format("To share Pi usage, run {0} and then sign in in Pi.", PiHarness.AuthCommand),
                PiHarness.Route.Unwritable => L10n.Text("The Claude Graft extension could not be installed in Pi."),
                PiHarness.Route.On => L10n.Text("Sharing with new Pi sessions"),
                _ => result?.Problem ?? L10n.Text("Starting shared usage…"),
            };
        return result?.CommandLine switch
        {
            { Route: CommandLineEnvironment.Route.On } => L10n.Text("Sharing with new Claude Code sessions"),
            { Route: CommandLineEnvironment.Route.Conflict, Conflict: { } name } => L10n.Format("Claude Code already sets {0} in its settings.", name),
            { Route: CommandLineEnvironment.Route.Unreadable } => L10n.Text("Claude Code's settings could not be read or changed."),
            _ => result?.Problem ?? L10n.Text("Starting shared usage…"),
        };
    }
    internal static bool IsOwn(string key, BorrowerAccount? own)
    {
        if (own is null) return false;
        if (PoolAccounts.Load().FirstOrDefault(a => a.Id == key) is { } saved)
            return Same(saved.AccountUuid, saved.OrganizationUuid);
        var profile = key == UsageSharing.MainKey ? GraftPaths.DefaultProfile
            : App.Store.Shortcuts.FirstOrDefault(s => s.Id.ToString() == key)?.ProfileDir;
        return profile is not null && Same(Graft.Account(profile), Graft.UsageOf(profile)?.Organization);

        bool Same(string? id, string? org) =>
            own.Id.Equals(id, StringComparison.OrdinalIgnoreCase)
            && (org is null || own.Organization is null || own.Organization.Equals(org, StringComparison.OrdinalIgnoreCase));
    }

    private void BuildMenu(MenuFlyout menu) => BuildMenu(menu, _key, _id, Manager, Draw);

    /// Built as it opens, so it lists the Claudes and accounts and how each stands now.
    internal static void BuildMenu(MenuFlyout menu, string borrower, string id, MainPage? manager, Action redraw)
    {
        menu.Items.Clear();
        if (manager is null) return;
        var lenders = UsageSharing.Load().Lenders.GetValueOrDefault(borrower) ?? [];
        var own = OwnOf(borrower);
        var accounts = PoolAccounts.Load();
        var choices = MainPage.SharingClaudes().Concat(accounts.Select(a => (Key: a.Id, Name: a.Title(accounts)))).ToList();
        choices.AddRange(lenders.Except(choices.Select(c => c.Key)).Select(k => (k, App.SharingName(k))));
        foreach (var (key, name) in choices)
        {
            var on = lenders.Contains(key);
            var same = IsOwn(key, own);
            var condition = on || same ? SharingText.Condition(key, App.SharingResult, same, DateTimeOffset.UtcNow) : "";
            var item = new ToggleMenuFlyoutItem
            {
                Text = condition.Length == 0 ? name : name + " · " + condition,
                IsChecked = on,
                IsEnabled = on || !same,
            };
            AutomationProperties.SetName(item, L10n.Format("Draw on {0}", name));
            AutomationProperties.SetAutomationId(item, id + ".sharing." + key);
            item.Click += async (_, _) => { await manager.ChangeLender(borrower, key, item.IsChecked); redraw(); };
            menu.Items.Add(item);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        var signIn = new MenuFlyoutItem { Text = L10n.Text("Sign in to another account…") };
        signIn.Click += async (_, _) => { await manager.SignInToLend(borrower, own?.Id, own?.Organization); redraw(); };
        menu.Items.Add(signIn);
        var about = new MenuFlyoutItem { Text = L10n.Text("About shared usage…") };
        about.Click += async (_, _) => await manager.ExplainSharing(agree: false, borrower);
        menu.Items.Add(about);
    }
}
