namespace ClaudeGraft.Core;

/// <summary>
/// The words the Accounts page explains itself with.
/// </summary>
public static class AccountsText
{
    public static string OrderExplanation => L10n.Text(
        "A new Code conversation starts on the first account with room. By default it stays there until the limit is reached, then stays on the next available account. By weekly reset puts the account whose week ends soonest first. With My order, you can switch back automatically after a reset. An account you choose for a conversation takes priority until you select Automatic.\n\nAn account with nothing left, or nothing left for the model asked for, is passed over wherever it stands: a model one account has run out of starts on the next, while the other models still start on the first.\n\nA conversation moves whole unless you choose a model to compact it first. A long one is then compacted the way Claude Code compacts one that has filled up: the latest messages stay as they are, and some detail of the earlier ones is lost. Pi's conversations always move whole, and so do all of them where Claude Code's own auto-compact is off.\n\nWith Auto-start on, an account is sent one short message whenever its five-hour window has run out, so the next window is already counting when you come to use it. Give an account times with the clock beside its switch and its window is opened at those times instead, when none is open then.");

    public static string AccountExplanation => L10n.Text(
        "An account signed in here can answer conversations for the apps you select. Turn on Auto-start to start its five-hour session from this PC.\n\nIts usage is what Anthropic said on its last answer.");

    public static string TimesNote => L10n.Text(
        "With times set, a five-hour window is opened at each of them if none is open then, and at no other time. A time this PC sleeps through is acted on for half an hour after it. Adding one turns Auto-start on.");

    public static string AccountStartNote => L10n.Text("Automatic starts for a signed-in account use Claude Code on this PC.");
}
