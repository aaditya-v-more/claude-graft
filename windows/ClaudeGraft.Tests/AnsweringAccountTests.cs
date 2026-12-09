using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class AnsweringAccountTests
{
    private static Allowance? Login(string key) => key switch
    {
        "main" => new("uuid-a", "org-1"),
        "two" or "account:b" => new("uuid-b", "org-1"),
        "account:other-org" => new("uuid-b", "org-2"),
        _ => null,
    };

    [Fact(DisplayName = "an account the Claude lists answers under its own key")]
    public void Listed() => Assert.Equal("two", AnsweringAccount.Among("two", ["main", "two"], Login));

    [Fact(DisplayName = "an account the relay names by another key is the member on the same login")]
    public void OtherKey() => Assert.Equal("two", AnsweringAccount.Among("account:b", ["main", "two"], Login));

    [Fact(DisplayName = "an account that is none of the Claude's members is not guessed at")]
    public void Stranger() => Assert.Null(AnsweringAccount.Among("account:c", ["main", "two"], Login));

    [Fact(DisplayName = "the same login in another organization is another account")]
    public void OtherOrganization() => Assert.Null(AnsweringAccount.Among("account:other-org", ["main", "two"], Login));

    [Fact(DisplayName = "an account with no five-hour limit has no five-hour figure")]
    public void NoFiveHour() => Assert.Null(AnsweringAccount.FromLimits(new PoolLimits { HasFiveHour = false, Week = 0.4 }).FiveHour);

    [Fact(DisplayName = "nothing answering names no member")]
    public void Nothing() => Assert.Null(AnsweringAccount.Among(null, ["main"], Login));

    [Fact(DisplayName = "what the relay heard of an account reads as whole percentages")]
    public void FromRelay()
    {
        var at = DateTimeOffset.UtcNow;
        var usage = AnsweringAccount.FromLimits(new PoolLimits { FiveHour = 0.16, Week = 0.4, Observed = at });
        Assert.Equal(16, usage.FiveHour);
        Assert.Equal(40, usage.Week);
        Assert.Equal(at, usage.Sampled);
    }
}
