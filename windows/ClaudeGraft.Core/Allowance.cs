namespace ClaudeGraft.Core;

public sealed record Allowance(string Account, string? Organization)
{
    public static Allowance? For(string? account, string? organization) =>
        string.IsNullOrWhiteSpace(account) ? null : new(account, organization);

    public static Allowance? ForProfile(string profile) =>
        Graft.Account(profile) is { } id ? new(id, Graft.UsageOf(profile)?.Organization) : null;

    public bool Matches(Allowance? other) =>
        other is not null && Account.Equals(other.Account, StringComparison.OrdinalIgnoreCase) &&
        (Organization is null || other.Organization is null || Organization.Equals(other.Organization, StringComparison.OrdinalIgnoreCase));

    // An older sign-in may have no organization. Keep it separate once two are known.
    public static Dictionary<string, string> Keys(IReadOnlyDictionary<string, Allowance?> known)
    {
        var multiple = known.Values.OfType<Allowance>().Where(a => a.Organization is not null)
            .GroupBy(a => a.Account, StringComparer.OrdinalIgnoreCase)
            .Where(g => g.Select(a => a.Organization).Distinct(StringComparer.OrdinalIgnoreCase).Skip(1).Any())
            .Select(g => g.Key).ToHashSet(StringComparer.OrdinalIgnoreCase);
        return known.ToDictionary(p => p.Key, p => p.Value is not { } a ? p.Key :
            multiple.Contains(a.Account) && a.Organization is not null
                ? (a.Account + "/" + a.Organization).ToLowerInvariant() : a.Account.ToLowerInvariant());
    }
}
