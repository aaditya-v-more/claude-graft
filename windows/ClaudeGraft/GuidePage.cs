using ClaudeGraft.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

public sealed class GuidePage : Page
{
    public GuidePage()
    {
        string[][] steps = [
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
            [L10n.Text("Choose the notification icon to see usage. Open Conversations to see which account answered a conversation."),
             L10n.Text("In Settings, turn on Show usage on the taskbar to see the Claude in front and its usage.")],
            [L10n.Text("Open Artifacts and press Sign In…. The one sign-in serves Artifacts, Projects and Search Chats alike."),
             L10n.Text("Add Account… signs in to a second address. Each page then shows every account’s work in one list."),
             L10n.Text("Search Chats looks through the chats of all of them at once. Open takes you to the one you pick."),
             L10n.Text("An address in several organizations chooses which one is shown, from its name at the top of the page.")],
            [L10n.Text("Open Dictation in the sidebar and turn on Dictate into any app."),
             DictationPage.HowTo(DictationKeys.Valid(App.Settings.DictationKey)),
             L10n.Text("Dictation types what you said where the cursor is. Turn on History if you want to keep the words.")],
        ];
        var topics = new ComboBox { Header = L10n.Text("Guide"), ItemsSource = new[] {
            L10n.Text("A Claude for every account"), L10n.Text("Shared usage"), L10n.Text("Accounts and sessions"), L10n.Text("The notification area"), L10n.Text("Artifacts, projects and chats"), L10n.Text("Dictation") } };
        AutomationProperties.SetAutomationId(topics, "guide.topic");
        var instructions = new StackPanel { Spacing = 12 };
        topics.SelectionChanged += (_, _) =>
        {
            instructions.Children.Clear();
            if (topics.SelectedIndex < 0) return;
            foreach (var step in steps[topics.SelectedIndex])
                instructions.Children.Add(new TextBlock { Text = step, TextWrapping = TextWrapping.Wrap });
        };
        topics.SelectedIndex = 0;
        var body = new StackPanel { Spacing = 16, Padding = new Thickness(16) };
        body.Children.Add(topics);
        body.Children.Add(instructions);
        Content = new ScrollViewer { Content = body };
    }
}
