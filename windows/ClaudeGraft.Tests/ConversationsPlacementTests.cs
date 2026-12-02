using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class ConversationsPlacementTests
{
    [Fact(DisplayName = "The flyout lists conversations exactly when they are not asked for in the tray")]
    public void FlyoutListsThemUnlessTheTrayDoes()
    {
        Assert.False(ConversationsPlacement.InFlyout(showInTray: true));
        Assert.True(ConversationsPlacement.InFlyout(showInTray: false));
    }
}
