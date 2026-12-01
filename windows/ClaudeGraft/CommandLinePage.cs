using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;

namespace ClaudeGraft;

public sealed class CommandLinePage : Page
{
    public Action? ChangeOrder { get; set; }

    public CommandLinePage()
    {
        var login = new TextBlock { TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetAutomationId(login, "command-line.login");
        var order = new TextBlock();
        var change = new Button { Content = L10n.Text("Change Order…") };
        change.Click += (_, _) => ChangeOrder?.Invoke();
        AutomationProperties.SetAutomationId(change, "command-line.order.change");
        var body = new StackPanel { Padding = new Thickness(16), Spacing = 12 };
        body.Children.Add(login);
        body.Children.Add(new TextBlock { Text = L10n.Text("Order of use") });
        body.Children.Add(order);
        body.Children.Add(change);
        Content = new ScrollViewer { Content = body };
        Loaded += (_, _) =>
        {
            login.Text = Graft.CommandLineEmail() is { Length: > 0 } email ? email
                : Graft.CommandLineLogin() is not null ? L10n.Text("Signed in")
                : L10n.Text("Not signed in. Run claude in a terminal and sign in first.");
            order.Text = UsageSharing.Load().Order.Count > 0 ? L10n.Text("My order") : L10n.Text("By weekly reset");
        };
    }
}
