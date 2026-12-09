using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class TokenAnalyticsTests
{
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
