namespace ClaudeGraft.Core;

/// Where the shared conversations are listed: in the tray when that is asked for, otherwise in the flyout.
public static class ConversationsPlacement
{
    public static bool InFlyout(bool showInTray) => !showInTray;
}
