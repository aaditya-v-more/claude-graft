using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class NavigationHistoryTests
{
    private static readonly Place Claude = new("claude:main"), Accounts = new("accounts"), Hub = new("settings"), Taskbar = new("settings", "taskbar");

    private static NavigationHistory Walked(params Place[] places)
    {
        var history = new NavigationHistory();
        foreach (var place in places) history.Visit(place);
        return history;
    }

    [Fact(DisplayName = "back from the newest place returns the one before it and forward returns to the newest")]
    public void BackThenForward()
    {
        var history = Walked(Claude, Accounts);
        Assert.True(history.TryBack(out var back));
        Assert.Equal(Claude, back);
        Assert.True(history.TryForward(out var forward));
        Assert.Equal(Accounts, forward);
    }

    [Fact(DisplayName = "a window that has shown one place has nowhere to go back or forward")]
    public void NothingToWalk()
    {
        var history = Walked(Claude);
        Assert.False(history.TryBack(out _));
        Assert.False(history.TryForward(out _));
        Assert.False(history.CanGoBack);
        Assert.False(history.CanGoForward);
    }

    [Fact(DisplayName = "a settings category goes back to the hub and forward opens the category again")]
    public void CategoryAndHub()
    {
        var history = Walked(Claude, Hub, Taskbar);
        Assert.True(history.TryBack(out var hub));
        Assert.Equal(Hub, hub);
        Assert.True(history.TryForward(out var category));
        Assert.Equal(Taskbar, category);
    }

    [Fact(DisplayName = "showing the place already shown adds no step to walk back through")]
    public void SamePlaceTwice()
    {
        var history = Walked(Claude, Accounts, Accounts);
        Assert.True(history.TryBack(out var back));
        Assert.Equal(Claude, back);
    }

    [Fact(DisplayName = "going somewhere new after stepping back drops the places that lay ahead")]
    public void NewPlaceDropsForward()
    {
        var history = Walked(Claude, Accounts);
        history.TryBack(out _);
        history.Visit(Hub);
        Assert.False(history.CanGoForward);
        Assert.True(history.TryBack(out var back));
        Assert.Equal(Claude, back);
    }

    [Fact(DisplayName = "the history keeps only the most recent places")]
    public void Capped()
    {
        var history = new NavigationHistory();
        for (var i = 0; i < 200; i++) history.Visit(new Place("page", i.ToString()));
        var steps = 0;
        while (history.TryBack(out _)) steps++;
        Assert.InRange(steps, 1, 100);
    }
}
