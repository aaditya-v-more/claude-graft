using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class WhatsNewTests
{
    [Fact(DisplayName = "only a returning install sees a new release line and its patch releases share that list")]
    public void OneAnnouncementPerLine()
    {
        var version = new Version(2, 3, 1);
        Assert.False(new WhatsNew().Due(version, false));
        Assert.True(new WhatsNew().Due(version, true));
        Assert.True(new WhatsNew("2.2").Due(version, true));
        Assert.False(new WhatsNew("2.3").Due(version, true));
    }
}
