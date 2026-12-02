using System.Text.Json;

namespace ClaudeGraft.Core;

public sealed record ConversationHolder(string Sender, string Member, string Account, DateTimeOffset At);

public static class ConversationHolders
{
    private static string FileName => Path.Combine(UsagePool.Directory, "conversation-holders.json");

    public static Dictionary<string, ConversationHolder> Load()
    {
        try { return JsonSerializer.Deserialize<Dictionary<string, ConversationHolder>>(File.ReadAllBytes(FileName)) ?? []; }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return []; }
    }

    public static void Remember(IReadOnlyDictionary<string, ConversationHolder> before, IEnumerable<PoolSession> sessions,
        IReadOnlyList<PoolMember> members)
    {
        var kept = before.ToDictionary();
        foreach (var session in sessions)
            if (session.Holder is { } fresh && (!kept.TryGetValue(session.Id, out var last) ||
                last is null || fresh.Sender != last.Sender || fresh.Member != last.Member || fresh.Account != last.Account || fresh.At - last.At >= TimeSpan.FromHours(1)))
                kept[session.Id] = fresh;
        var next = kept.Where(p => p.Value is { } h && members.Any(m => m.Id == h.Member && m.AccountKey == h.Account)
                && members.Any(m => m.Id == h.Sender && m.BorrowsFrom is { Count: > 0 } allowed &&
                    (h.Member == m.Id || allowed.Contains(h.Member))))
            .OrderByDescending(p => p.Value.At).ThenBy(p => p.Key, StringComparer.Ordinal).Take(256).ToDictionary();
        if (next.Count == before.Count && next.All(p => before.TryGetValue(p.Key, out var h) && h == p.Value)) return;
        try
        {
            Directory.CreateDirectory(UsagePool.Directory);
            AtomicWrite.Bytes(FileName, JsonSerializer.SerializeToUtf8Bytes(next));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
