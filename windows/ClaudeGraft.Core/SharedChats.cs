namespace ClaudeGraft.Core;

/// <summary>
/// The conversations the flyout lists, each with the account answering it and
/// the accounts it could be moved to. Only a Claude that draws on another
/// account has any, and the one on screen in the Claude in front comes first.
/// </summary>
public static class SharedChats
{
    public enum Source { All, Desktop, Cli, Pi }

    public static List<Chat> Recent(IEnumerable<Chat> chats, Source source, DateTimeOffset now) =>
        chats.Where(chat => chat.LastAt >= now.AddDays(-1))
            .OrderByDescending(chat => chat.LastAt).Take(50)
            .Where(chat => Includes(source, chat.Claude)).ToList();

    public static bool Includes(Source source, string sender) => source == Source.All || source == (sender switch
    {
        UsageSharing.CliKey => Source.Cli,
        UsageSharing.PiKey => Source.Pi,
        _ => Source.Desktop,
    });

    public sealed record Chat
    {
        /// Claude Code's session id, which the relay keys conversations by.
        public required string Id { get; init; }
        public string? Title { get; init; }
        public required string Claude { get; init; }
        public string? ServedBy { get; init; }
        public string? Assigned { get; init; }
        /// The account chosen had no room, so another answered in its place.
        public bool PassedOver { get; init; }
        public DateTimeOffset LastAt { get; init; }
        /// The sender first, then what it may draw on.
        public IReadOnlyList<string> Choices { get; init; } = [];
    }

    /// What one record says about a conversation, found by its Claude Code session.
    /// CarriedOn: the session is an earlier half of a chat whose record has moved on to a newer one.
    public sealed record Record(string? Title, bool Archived, bool CarriedOn = false);

    /// Records oldest focus first. A session some record still holds as current is never marked carried on.
    public static Dictionary<string, Record> ByCli(IEnumerable<ChatFocus.Record> byFocus)
    {
        var records = byFocus.ToList();
        var byCli = new Dictionary<string, Record>();
        foreach (var r in records)
            if (r.Cli is not null) byCli[r.Cli] = new Record(r.Title, r.Archived);
        foreach (var r in records)
            foreach (var prior in r.PriorCli ?? [])
                byCli.TryAdd(prior, new Record(r.Title, r.Archived, CarriedOn: true));
        return byCli;
    }

    public static List<Chat> Build(RelayStatus? status, UsageSharing sharing, Func<string, Record?> record,
        string? frontClaude, string? onScreen, Func<PoolSession, Record?>? externalRecord = null)
    {
        if (status is null) return [];
        var chats = new List<Chat>();
        foreach (var session in status.Sessions)
        {
            if (sharing.Lenders.GetValueOrDefault(session.From) is not { Count: > 0 } lenders) continue;
            var found = UsageSharing.IsExternal(session.From) && externalRecord is not null ? externalRecord(session) : record(session.Id);
            if (session.From == UsageSharing.CliKey && externalRecord is not null && found is null) continue;
            // Put away, it leaves the list as it leaves the sidebar.
            if (found?.Archived == true || found?.CarriedOn == true) continue;
            var assignment = sharing.Assignments.GetValueOrDefault(session.Id);
            var assigned = assignment?.To;
            chats.Add(new Chat
            {
                Id = session.Id,
                Title = found?.Title,
                Claude = session.From,
                ServedBy = session.ServedBy,
                Assigned = assigned,
                // An account already known to be full is never asked, so it is
                // in no list of those passed over; answered by another since it
                // was chosen says the same.
                PassedOver = assignment is not null && session.ServedBy is not null && session.ServedBy != assigned
                    && session.LastAt > assignment.At,
                LastAt = session.LastAt,
                Choices = lenders.Prepend(session.From).Distinct().ToList(),
            });
        }
        return chats
            .OrderByDescending(c => c.Claude == frontClaude && c.Id == onScreen)
            .ThenByDescending(c => c.Claude == frontClaude)
            .ThenByDescending(c => c.LastAt)
            .ToList();
    }

    /// Who answers it now: the account it was moved to, until one answers in
    /// its place for want of room, and otherwise the one that answered last.
    public static string? AnsweringKey(Chat chat) => chat.PassedOver ? chat.ServedBy : chat.Assigned ?? chat.ServedBy;

    /// The same for one conversation. A relay just replaced has heard of none, but
    /// honours the account chosen for it, so that choice stands until it has.
    public static string? AnsweringKey(RelayStatus? status, UsageSharing sharing, string claude, string session)
    {
        if (status is null) return null;
        return Build(status, sharing, _ => null, claude, session).FirstOrDefault(c => c.Id == session) is { } chat
            ? AnsweringKey(chat) : sharing.Assignments.GetValueOrDefault(session)?.To;
    }

    /// Moving a conversation by hand; null leaves it to the ranking again.
    public static UsageSharing Assign(UsageSharing sharing, string session, string? to, DateTimeOffset now)
    {
        var assignments = new Dictionary<string, UsageSharing.Assignment>(sharing.Assignments);
        if (to is null) assignments.Remove(session);
        else assignments[session] = new UsageSharing.Assignment(to, now);
        // A choice outranks the ranking until a day of quiet, then is forgotten.
        foreach (var (id, a) in assignments.ToList())
            if (now - a.At > TimeSpan.FromDays(1) && id != session) assignments.Remove(id);
        return sharing with { Assignments = assignments };
    }

    public static UsageSharing SetLender(UsageSharing sharing, string claude, string lender, bool on)
    {
        var lenders = sharing.Lenders.ToDictionary(l => l.Key, l => l.Value.ToList());
        var list = lenders.TryGetValue(claude, out var l) ? l : lenders[claude] = new();
        list.Remove(lender);
        if (on && lender != claude) list.Add(lender);
        if (list.Count == 0) lenders.Remove(claude);
        return sharing with { Lenders = lenders };
    }
}
