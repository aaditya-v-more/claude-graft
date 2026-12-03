namespace ClaudeGraft.Core;

/// <summary>
/// Which account the strip's figure belongs to: the one answering the conversation
/// on screen, which the relay may name by a different key than the Claude lists it under.
/// </summary>
public static class AnsweringAccount
{
    /// The member of a Claude's own list that <paramref name="key"/> stands for, by
    /// name or by being the same login; null when none of them is.
    public static string? Among(string? key, IReadOnlyList<string> members, Func<string, Allowance?> allowanceOf)
    {
        if (key is null) return null;
        if (members.Contains(key)) return key;
        return allowanceOf(key) is { } wanted ? members.FirstOrDefault(m => wanted.Matches(allowanceOf(m))) : null;
    }

    /// What the relay last heard of an account no profile here stands for, as the
    /// whole-percent figures every other reading is shown in.
    public static Usage FromLimits(PoolLimits limits) => new()
    {
        FiveHour = limits.HasFiveHour == false ? null : (int)Math.Round(limits.FiveHour * 100),
        FiveHourReset = limits.FiveHourReset,
        Week = (int)Math.Round(limits.Week * 100),
        WeekReset = limits.WeekReset,
        Sampled = limits.Observed,
    };
}
