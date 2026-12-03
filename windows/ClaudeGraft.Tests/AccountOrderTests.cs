using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class AccountOrderTests
{
    private static readonly DateTimeOffset Now = new(2026, 11, 20, 12, 0, 0, TimeSpan.Zero);

    private static List<string> Ordered(List<string> placed, Dictionary<string, DateTimeOffset> resets, params string[] keys) =>
        AccountOrder.Order(keys, placed, k => resets.TryGetValue(k, out var r) ? r : null, k => k, Now);

    [Fact(DisplayName = "with no order set the account whose week ends soonest goes first and one with no reset goes last")]
    public void ByReset()
    {
        var resets = new Dictionary<string, DateTimeOffset> { ["a"] = Now.AddDays(3), ["b"] = Now.AddDays(1) };
        Assert.Equal(["b", "a", "c"], Ordered([], resets, "a", "c", "b"));
    }

    [Fact(DisplayName = "accounts somebody placed keep their places and the rest follow by reset")]
    public void PlacedFirst()
    {
        var resets = new Dictionary<string, DateTimeOffset> { ["a"] = Now.AddDays(1), ["b"] = Now.AddDays(3), ["c"] = Now.AddDays(2) };
        Assert.Equal(["b", "a", "c"], Ordered(["b"], resets, "a", "b", "c"));
    }

    [Fact(DisplayName = "moving an account puts it at the place and shifts the others")]
    public void Moves()
    {
        Assert.Equal(["c", "a", "b"], AccountOrder.Moved(["a", "b", "c"], "c", 0));
        Assert.Equal(["b", "a", "c"], AccountOrder.Moved(["a", "b", "c"], "a", 1));
    }

    [Fact(DisplayName = "a move off either end leaves the order as it was")]
    public void MovesOffTheEnds()
    {
        Assert.Equal(["a", "b"], AccountOrder.Moved(["a", "b"], "a", -1));
        Assert.Equal(["a", "b"], AccountOrder.Moved(["a", "b"], "b", 2));
        Assert.Equal(["a", "b"], AccountOrder.Moved(["a", "b"], "x", 0));
    }

    [Fact(DisplayName = "a removed account leaves every Claude's list and the order, and a Claude left with none has no list")]
    public void Removed()
    {
        var sharing = new UsageSharing
        {
            Order = ["a", "account:1", "b"],
            Lenders = new() { ["main"] = ["account:1", "a"], ["two"] = ["account:1"] },
        };
        var next = AccountOrder.Without(sharing, "account:1");
        Assert.Equal(["a", "b"], next.Order);
        Assert.Equal(["a"], Assert.Single(next.Lenders).Value);
    }

    [Fact(DisplayName = "the week line carries the time left, and just the week once the reset has passed")]
    public void WeekLine()
    {
        Assert.Equal("Week 20% (3d 23h 58m)", AccountOrder.WeekLine(20, Now.AddDays(3).AddHours(23).AddMinutes(58).AddSeconds(30), Now));
        Assert.Equal("Week 20%", AccountOrder.WeekLine(20, Now.AddMinutes(-1), Now));
        Assert.Equal("Week 20%", AccountOrder.WeekLine(20, null, Now));
    }
}
