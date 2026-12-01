using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class TokenAnalyticsTests
{
    [Fact(DisplayName = "the daily chart groups API cost by local date and account and keeps unpriced answers at zero")]
    public void DailyTotals()
    {
        var at = new DateTimeOffset(2026, 11, 24, 1, 0, 0, TimeSpan.Zero);
        var answer = new TokenAnswer("id", "request", "s", null, at, "claude-haiku-4-5", false, 1_000_000, 0, 0, 0, 0);
        var west = TimeZoneInfo.CreateCustomTimeZone("test", TimeSpan.FromHours(-5), "test", "test");
        var days = TokenAnalytics.DailyCosts([new(answer, "Work"), new(answer, "Work"), new(answer with { Model = "other" }, "Personal"),
            new(answer with { At = at.AddHours(5) }, "Work")], west);
        Assert.Equal(2m, days[new(2026, 11, 23)]["Work"]);
        Assert.Equal(0m, days[new(2026, 11, 23)]["Personal"]);
        Assert.Equal(1m, days[new(2026, 11, 24)]["Work"]);
    }

    [Fact(DisplayName = "an incomplete answer is read when finished and each fork counts the final output once")]
    public void CountsCompleteAnswers()
    {
        using var temp = new TempDir();
        var file = Path.Combine(temp.Dir("project"), "session.jsonl");
        var line = """{"type":"assistant","timestamp":"2026-11-23T12:00:00Z","message":{"id":"answer","model":"claude-haiku-4-5-20251001","usage":{"input_tokens":10,"output_tokens":2}}}""";
        File.WriteAllText(file, line);
        var partial = TokenAnalytics.ReadFile(file, null);
        Assert.Empty(partial.Answers);
        File.AppendAllText(file, "\n");
        var full = TokenAnalytics.ReadFile(file, partial);
        var answer = Assert.Single(full.Answers);
        Assert.Equal(.000020m, answer.ApiCost());
        var fork = full with { Answers = [answer with { Output = 20 }, answer] };
        Assert.Equal(20, Assert.Single(TokenAnalytics.Unique([full, fork])).Output);
    }
}
