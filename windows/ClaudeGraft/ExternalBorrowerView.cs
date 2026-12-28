using ClaudeGraft.Core;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

/// What the Command Line and Pi pages say about their login and route, and the menu that adds accounts to either.
internal static class ExternalBorrowerView
{
    public static string Explanation(string key) => L10n.Text("Model requests can be answered by the accounts chosen here. By default, each conversation stays on its answering account while that account has room. A request answered by another account carries the conversation to that account.")
        // Pi compacts for itself, so the setting never reaches it.
        + (key == UsageSharing.CliKey ? " " + L10n.Text("To have a long one compacted first, choose a model under Accounts.") : "");

    internal static BorrowerAccount? OwnOf(string key) => App.SharingResult?.Borrowers.GetValueOrDefault(key)?.Account
        ?? (key == UsageSharing.CliKey ? BorrowerAccount.CommandLine() : null);

    /// Who the login belongs to, or why there is none.
    internal static string LoginLine(string key)
    {
        var borrower = App.SharingResult?.Borrowers.GetValueOrDefault(key);
        if (key == UsageSharing.PiKey && !PiHarness.Installed) return L10n.Text("Pi is not installed on this PC.");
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
