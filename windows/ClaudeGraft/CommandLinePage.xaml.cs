using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;

namespace ClaudeGraft;

public sealed partial class CommandLinePage : Page
{
    public Action? ChangeOrder { get; set; }

    public CommandLinePage()
    {
        InitializeComponent();
        NavigationCacheMode = NavigationCacheMode.Required;
        Loaded += (_, _) =>
        {
            LoginText.Text = Graft.CommandLineEmail() is { Length: > 0 } email ? email
                : Graft.CommandLineLogin() is not null ? L10n.Text("Signed in")
                : L10n.Text("Not signed in. Run claude in a terminal and sign in first.");
            OrderText.Text = UsageSharing.Load().Order.Count > 0 ? L10n.Text("My order") : L10n.Text("By weekly reset");
        };
    }

    private void ChangeOrder_Click(object sender, RoutedEventArgs e) => ChangeOrder?.Invoke();
}
