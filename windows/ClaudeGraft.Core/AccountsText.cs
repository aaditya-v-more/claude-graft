namespace ClaudeGraft.Core;

/// <summary>
/// The words the Accounts page explains itself with.
/// </summary>
public static class AccountsText
{
    public static string OrderExplanation => L10n.Text(
        "Where Claudes share usage, a new conversation in the Code tab starts on the first account here that has room, and stays on it until that account has nothing left or you move it. It then goes to the next with room, and stays on that one, however long it sits and whichever week ends first by then. By weekly reset, the account whose week starts again soonest goes first, so what would be lost first is spent first.\n\nAn account with nothing left, or nothing left for the model asked for, is passed over wherever it stands: a model one account has run out of starts on the next, while the other models still start on the first.\n\nWith Auto-start on, an account is sent one short message whenever its five-hour window has run out, so the next window is already counting when you come to use it. Give an account times with the clock beside its switch and its window is opened at those times instead, when none is open then.");

    public static string AccountExplanation => L10n.Text(
        "An account signed in here has no Claude of its own. It answers the Code tab of the Claudes that draw on it, and nothing else about it is used.\n\nIts usage is what Anthropic said on its last answer.");

    public static string TimesNote => L10n.Text(
        "With times set, a five-hour window is opened at each of them if none is open then, and at no other time. A time this PC sleeps through is acted on for half an hour after it. Adding one turns Auto-start on.");

    public static string AccountStartNote => L10n.Text("Automatic starts for a signed-in account use Claude Code on this PC.");
}
