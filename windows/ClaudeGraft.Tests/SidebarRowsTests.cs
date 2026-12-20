using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public sealed class SidebarRowsTests
{
    [Theory(DisplayName = "expanding two shortcuts leaves all pages visible above the footer")]
    [InlineData(379)]
    [InlineData(544)]
    [InlineData(600)]
    public void Expanded(double viewport)
    {
        var rows = SidebarRows.Fit(viewport, 15, 3, 3);
        Assert.True(rows.Compact);
        Assert.InRange(rows.Height, 24, 36);
        Assert.True(15 * (rows.Height + 2 * rows.Inset) <= viewport);
    }

    [Fact(DisplayName = "a taller pane or folding the group brings back headings and captions when they fit")]
    public void Roomy()
    {
        Assert.Equal(SidebarRows.Normal, SidebarRows.Fit(780, 15, 3, 3));
        Assert.Equal(SidebarRows.Normal, SidebarRows.Fit(600, 11, 3, 0));
    }

    [Fact(DisplayName = "a long list scrolls rather than shrinking the Open buttons below 24")]
    public void Crowded()
    {
        var rows = SidebarRows.Fit(379, 40, 3, 28);
        Assert.Equal(24, rows.Height);
        Assert.Equal(0, rows.Inset);
    }
}
