namespace ClaudeGraft.Core;

/// <summary>
/// The order accounts are used up in, as the Accounts page lists it: those
/// somebody placed first, in the order placed, then the rest by their next
/// weekly reset.
/// </summary>
public static class AccountOrder
{
    // A borrower with its own login needs a switch point even without a desktop profile.
    public static IEnumerable<(string Key, BorrowerAccount Account)> StandaloneBorrowers(
        UsageSharing sharing, IReadOnlyDictionary<string, SharedUsage.Borrower>? borrowers,
        IEnumerable<string> listedAllowances)
    {
        if (borrowers is null) yield break;
        var seen = listedAllowances.ToHashSet();
        foreach (var key in new[] { UsageSharing.CliKey, UsageSharing.PiKey })
        {
            if (sharing.Lenders.GetValueOrDefault(key) is not { Count: > 0 } ||
                borrowers.GetValueOrDefault(key)?.Account is not { } account) continue;
            if (seen.Add(PoolMember.KeyFor(key, account.Id, account.Organization))) yield return (key, account);
        }
    }

    public static List<string> Order(IEnumerable<string> keys, List<string> placed,
        Func<string, DateTimeOffset?> resetOf, Func<string, string> nameOf, DateTimeOffset now) =>
        keys.OrderBy(k => placed.IndexOf(k) is var rank && rank >= 0 ? rank : int.MaxValue)
            .ThenBy(k => PoolPolicy.NextWeekReset(resetOf(k), now) ?? DateTimeOffset.MaxValue)
            .ThenBy(nameOf).ToList();

    /// Puts one account at a place; a place off either end leaves the list as it was.
    public static List<string> Moved(IReadOnlyList<string> keys, string key, int place)
    {
        var moved = keys.ToList();
        if (!moved.Remove(key) || place < 0 || place > moved.Count) return keys.ToList();
        moved.Insert(place, key);
        return moved;
    }

    /// An account taken out of every Claude that drew on it and out of the order.
    public static UsageSharing Without(UsageSharing sharing, string account) => sharing with
    {
        Order = sharing.Order.Where(k => k != account).ToList(),
        Lenders = sharing.Lenders
            .Select(l => (l.Key, Value: l.Value.Where(k => k != account).ToList()))
            .Where(l => l.Value.Count > 0)
            .ToDictionary(l => l.Key, l => l.Value),
    };

    /// "Week 20% (3d 23h 58m)", or the week alone once its reset has passed or is unknown.
    public static string WeekLine(int week, DateTimeOffset? reset, DateTimeOffset now)
    {
        var line = L10n.Format("Week {0}%", week);
        return reset is { } at && Graft.Countdown(at, now) is { } left ? $"{line} ({left})" : line;
    }
}
