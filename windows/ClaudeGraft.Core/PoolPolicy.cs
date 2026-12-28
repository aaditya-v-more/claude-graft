using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace ClaudeGraft.Core;

/// <summary>
/// One account as the relay is told about it: a Claude, or an account signed
/// in through Graft. Tokens travel only over the relay's pipe and live only in
/// its memory, so a relay that restarts passes everything through until told.
/// </summary>
public sealed record PoolMember
{
    public required string Id { get; init; }
    public string Name { get; init; } = "";
    /// Two members on one account are one allowance.
    public string? Account { get; init; }
    public string? Organization { get; init; }
    /// Digests of every current token the profile holds, which is how a
    /// request is traced to its Claude.
    public IReadOnlyList<string> Identify { get; init; } = [];
    /// The token lent to others; null leaves a Claude able to borrow but not lend.
    public string? Token { get; init; }
    public PoolLimits? Limits { get; init; }
    public int? WeeklyTarget { get; init; }
    /// The members whose accounts may answer this one's Claude Code.
    public IReadOnlyList<string>? BorrowsFrom { get; init; }
    /// Its own account answers none of its requests that another could take.
    public bool OwnOff { get; init; }

    public string AccountKey => KeyFor(Id, Account, Organization);
    public static string KeyFor(string id, string? account, string? organization) =>
        account is null ? id : (account + "/" + organization).ToLowerInvariant();

    public bool SameAllowance(PoolMember other) => Id == other.Id ||
        (Account is not null && Account.Equals(other.Account, StringComparison.OrdinalIgnoreCase)
         && (Organization is null || other.Organization is null || Organization.Equals(other.Organization, StringComparison.OrdinalIgnoreCase)));
}

public sealed record PoolConfiguration
{
    public IReadOnlyDictionary<string, ConversationHolder>? Holders { get; init; }
    public bool Enabled { get; init; }
    public IReadOnlyList<string>? Order { get; init; }
    public bool ReturnToPreferred { get; init; }
    /// The model that writes a long conversation's summary before another
    /// account answers it. Null moves it whole.
    public string? CompactModel { get; init; }
    public IReadOnlyList<PoolMember> Members { get; init; } = [];
    /// Conversations somebody moved by hand, by session, to the member that
    /// should answer them.
    public IReadOnlyDictionary<string, string>? Assignments { get; init; }
}

[JsonConverter(typeof(JsonStringEnumConverter<PoolPassReason>))]
public enum PoolPassReason { Full, Login, Refused, Unreachable }

public sealed record PoolPass(string Id, PoolPassReason Reason);

public sealed record PoolRouting(DateTimeOffset At, string From, string ServedBy, int Status,
    IReadOnlyList<PoolPass> PassedOver, string? Model, string? Session);

/// A conversation the relay has carried, by Claude Code's session id.
public sealed record PoolSession
{
    public ConversationHolder? Holder { get; init; }
    public required string Id { get; init; }
    public required string From { get; init; }
    public string? ServedBy { get; init; }
    public DateTimeOffset LastAt { get; init; }
    public int Requests { get; init; }
    public string? Model { get; init; }
    public DateTimeOffset? CachedUntil { get; init; }
    public IReadOnlyList<PoolPass> PassedOver { get; init; } = [];
    /// Null for one already under way when the relay first saw it.
    public DateTimeOffset? StartedAt { get; init; }
    /// The last turn a person typed, as against a tool's answer carried on.
    public DateTimeOffset? PromptedAt { get; init; }
}

public sealed record PoolMemberStatus
{
    public required string Id { get; init; }
    public PoolLimits? Limits { get; init; }
    public int Served { get; init; }
    public DateTimeOffset? LastServed { get; init; }
    /// The last request carrying this member's own token: the only sign its
    /// Claude is actually connected.
    public DateTimeOffset? LastSeen { get; init; }
    public bool TokenRefused { get; init; }
}

/// <summary>
/// What an account has left as the service last said, as fractions the way
/// the response headers carry them.
/// </summary>
public sealed record PoolLimits
{
    public double FiveHour { get; init; }
    public bool? HasFiveHour { get; init; }
    public DateTimeOffset? FiveHourReset { get; init; }
    public double Week { get; init; }
    public bool HasWeek { get; init; } = true;
    public DateTimeOffset? WeekReset { get; init; }
    /// Set when the service said no outright, until the time it named.
    public DateTimeOffset? RefusedUntil { get; init; }
    public DateTimeOffset Observed { get; init; }
    public sealed record Window(double Used, DateTimeOffset? Reset);
    public IReadOnlyDictionary<string, Window>? Models { get; init; }

    internal const string Prefix = "anthropic-ratelimit-unified-";
    internal static double? Number(string? raw) => double.TryParse(raw, System.Globalization.NumberStyles.Float,
        System.Globalization.CultureInfo.InvariantCulture, out var value) && double.IsFinite(value) ? value : null;
    internal static DateTimeOffset? Reset(string? raw) => Number(raw) is double seconds && seconds is >= 0 and <= 253402300799
        ? DateTimeOffset.FromUnixTimeMilliseconds((long)(seconds * 1000)) : null;

    /// Every answer from /v1/messages carries the account's unified limits;
    /// null when one carried none, which is any that never reached the model.
    public static PoolLimits? Parse(IReadOnlyList<(string Name, string Value)> headers, DateTimeOffset now, PoolLimits? prior = null)
    {
        string? Value(string name) => headers.FirstOrDefault(h => h.Name.Equals(name, StringComparison.OrdinalIgnoreCase)).Value;
        double? Fraction(string name) => Number(Value(Prefix + name)) is double used && used >= 0 && used * 100 <= int.MaxValue
            ? used : null;
        var five = Fraction("5h-utilization");
        var week = Fraction("7d-utilization");
        var fiveReset = Reset(Value(Prefix + "5h-reset"));
        var status = Value(Prefix + "status");
        if (five is null && week is null && status is null) return null;
        var refused = status == "rejected" && !PoolPolicy.CountsOneModel(Value(Prefix + "representative-claim"))
            ? Reset(Value(Prefix + "reset")) ?? now.AddSeconds(60) : (DateTimeOffset?)null;
        // A status-only 429 is not a new reading, and one window can't reset the other.
        if (five is null && week is null && prior != null)
            return prior with { RefusedUntil = refused ?? prior.RefusedUntil };
        var weekReset = Reset(Value(Prefix + "7d-reset"));
        return new PoolLimits
        {
            FiveHour = five ?? prior?.FiveHour ?? 0,
            HasFiveHour = five != null ? true : prior?.HasFiveHour ?? (fiveReset != null ? true : week != null ? false : (bool?)null),
            FiveHourReset = five == null && prior != null ? prior.FiveHourReset
                : fiveReset ?? (prior?.FiveHourReset > now ? prior.FiveHourReset : null),
            Week = week ?? prior?.Week ?? 0,
            HasWeek = week != null || prior?.HasWeek == true,
            WeekReset = week == null ? prior?.WeekReset : weekReset ?? (prior?.WeekReset > now ? prior.WeekReset : null),
            RefusedUntil = refused,
            Observed = now,
        };
    }

    /// A reading from the usage endpoint, in percentages. An account with no
    /// five-hour window can never be full on one.
    public static PoolLimits FromPercent(int? fiveHour, DateTimeOffset? fiveHourReset, int week, DateTimeOffset? weekReset, DateTimeOffset observed) =>
        new() { FiveHour = (fiveHour ?? 0) / 100.0, HasFiveHour = fiveHour != null, FiveHourReset = fiveHourReset, Week = week / 100.0, WeekReset = weekReset, Observed = observed };

    public static PoolLimits FromUsage(Usage usage, DateTimeOffset observed) =>
        FromPercent(usage.FiveHour, usage.FiveHourReset, usage.Week, usage.WeekReset, observed) with
        {
            Models = usage.Fable is int fable ? new Dictionary<string, Window> { ["fable"] = new(fable / 100.0, usage.FableReset) } : null,
        };
}

/// <summary>
/// Which account answers a request, and in what order to fall back. The one
/// whose week resets soonest goes first, since what it has left expires first.
/// </summary>
public static class PoolPolicy
{
    /// Short of a hundred: a request is checked against the limit as it
    /// starts, so the last one in at 99% goes through and the next is refused.
    public const double FiveHourCeiling = 0.98;
    public const double WeekCeiling = 0.99;
    public const int MinimumWeeklyTarget = 50;
    public const int DefaultWeeklyTarget = 99;

    /// A prompt cache lives on the account that wrote it, five minutes from
    /// last use unless the request asked for an hour.
    public static readonly TimeSpan ShortCache = TimeSpan.FromMinutes(5);
    public static readonly TimeSpan LongCache = TimeSpan.FromHours(1);

    public static TimeSpan CacheLifetime(ReadOnlySpan<byte> body) =>
        body.IndexOf("\"ttl\":\"1h\""u8) >= 0 ? LongCache : ShortCache;

    /// Shut is one that said no to the model being asked for and may yet take another.
    public sealed record Account(string Id, PoolLimits? Limits, bool Usable, int? WeeklyTarget = null, bool Shut = false)
    {
        public bool AtTarget(DateTimeOffset now) =>
            WeeklyTarget is int target && target is >= MinimumWeeklyTarget and < DefaultWeeklyTarget
            && Limits is { } limits && limits.Week >= target / 100.0
            && (limits.WeekReset ?? DateTimeOffset.MaxValue) > now;
    }

    /// A reset already past starts the week again on the same weekday.
    public static DateTimeOffset? NextWeekReset(DateTimeOffset? reset, DateTimeOffset now)
    {
        if (reset is not DateTimeOffset r) return null;
        while (r <= now) r = r.AddDays(7);
        return r;
    }

    internal static bool CountsOneModel(string? claim) => claim?.StartsWith("seven_day_", StringComparison.Ordinal) == true;

    public static bool HasRoom(PoolLimits? limits, DateTimeOffset now, string? family = null)
    {
        if (limits is null) return true;
        if (limits.RefusedUntil > now) return false;
        if (limits.FiveHour >= FiveHourCeiling && (limits.FiveHourReset ?? DateTimeOffset.MaxValue) > now) return false;
        if (limits.Week >= WeekCeiling && (limits.WeekReset ?? DateTimeOffset.MaxValue) > now) return false;
        if (family != null && limits.Models?.GetValueOrDefault(family) is { } window
            && window.Used >= WeekCeiling && (window.Reset ?? DateTimeOffset.MaxValue) > now) return false;
        return true;
    }

    public static DateTimeOffset? FullUntil(PoolLimits limits, DateTimeOffset now, string? family = null)
    {
        var closed = new List<DateTimeOffset?>();
        if (limits.RefusedUntil > now) closed.Add(limits.RefusedUntil);
        if (limits.FiveHour >= FiveHourCeiling && (limits.FiveHourReset ?? DateTimeOffset.MaxValue) > now) closed.Add(limits.FiveHourReset);
        if (limits.Week >= WeekCeiling && (limits.WeekReset ?? DateTimeOffset.MaxValue) > now) closed.Add(limits.WeekReset);
        if (family != null && limits.Models?.GetValueOrDefault(family) is { } window
            && window.Used >= WeekCeiling && (window.Reset ?? DateTimeOffset.MaxValue) > now) closed.Add(window.Reset);
        return closed.Contains(null) ? null : closed.Max();
    }

    /// Whom to ask when nobody has room and the sender's own account is turned
    /// off: the one with room again soonest, whose refusal says when that is.
    /// One that only lacks this model has no time to give, so it comes last.
    public static string? Soonest(IEnumerable<Account> accounts, DateTimeOffset now, string? family = null) =>
        accounts.Where(a => a.Usable).OrderBy(a => a.Shut)
            .ThenBy(a => (a.Limits is { } limits ? FullUntil(limits, now, family) : null) ?? DateTimeOffset.MaxValue)
            .ThenBy(a => a.Id, StringComparer.Ordinal).FirstOrDefault()?.Id;

    /// Best first. The sender is in wherever it ranked, or last when it has no
    /// room either. An account not yet heard from goes after every account with
    /// a known reset. prefer goes in front for as long as each still has room.
    public static List<string> Order(string own, IReadOnlyList<Account> accounts, IReadOnlyList<string>? prefer, DateTimeOffset now, string? family = null)
    {
        var open = accounts.Where(a => a.Usable && !a.Shut && HasRoom(a.Limits, now, family)).ToList();
        open.Sort((a, b) =>
        {
            var ra = NextWeekReset(a.Limits?.WeekReset, now);
            var rb = NextWeekReset(b.Limits?.WeekReset, now);
            if (ra is not null && rb is not null && ra != rb) return ra.Value.CompareTo(rb.Value);
            if (ra is not null && rb is null) return -1;
            if (ra is null && rb is not null) return 1;
            // Staying on the sender's own account costs nothing, so it wins a tie.
            if ((a.Id == own) != (b.Id == own)) return a.Id == own ? -1 : 1;
            return string.CompareOrdinal(a.Id, b.Id);
        });
        foreach (var id in (prefer ?? []).Reverse())
        {
            var index = open.FindIndex(a => a.Id == id);
            if (index < 0) continue;
            var preferred = open[index];
            open.RemoveAt(index);
            open.Insert(0, preferred);
        }
        // Reserve room for work outside the relay, not at the cost of a
        // refusal. Keep the usual order within each group of usable accounts.
        var ids = open.OrderBy(a => a.AtTarget(now)).Select(a => a.Id).ToList();
        if (!ids.Contains(own)) ids.Add(own);
        return ids;
    }

    public abstract record Outcome
    {
        public sealed record Deliver : Outcome;
        /// No room; try the next account.
        public sealed record Exhausted(DateTimeOffset Until) : Outcome;
        public sealed record ModelExhausted(DateTimeOffset Until) : Outcome;
        /// A borrowed token was refused; not offered again until it changes.
        public sealed record LoginRefused : Outcome;
        /// The borrowed account cannot serve this request: a model or feature
        /// its plan lacks. It goes back to the sender.
        public sealed record RefusedForAccount : Outcome;
    }

    /// Decided from the status line and headers alone, before a byte of the
    /// answer reaches Claude Code.
    public static Outcome OutcomeOf(int status, IReadOnlyList<(string Name, string Value)> headers, bool borrowed, DateTimeOffset now)
    {
        switch (status)
        {
            case 429:
                string? Value(string name) => headers.FirstOrDefault(h => h.Name.Equals(name, StringComparison.OrdinalIgnoreCase)).Value;
                var rejected = Value(PoolLimits.Prefix + "status") == "rejected";
                var until = now.AddMinutes(1);
                var retry = Value("retry-after");
                if (rejected)
                    until = PoolLimits.Reset(Value(PoolLimits.Prefix + "reset")) ?? until;
                else if (PoolLimits.Number(retry) is double seconds && seconds is >= 0 and <= int.MaxValue)
                    until = now.AddSeconds(seconds);
                else if (System.Net.Http.Headers.RetryConditionHeaderValue.TryParse(retry, out var wait))
                    until = wait.Date ?? now.Add(wait.Delta ?? TimeSpan.FromMinutes(1));
                return CountsOneModel(Value(PoolLimits.Prefix + "representative-claim"))
                    ? new Outcome.ModelExhausted(until) : new Outcome.Exhausted(until);
            case 401:
                return borrowed ? new Outcome.LoginRefused() : new Outcome.Deliver();
            case 400 or 403 or 404:
                return borrowed ? new Outcome.RefusedForAccount() : new Outcome.Deliver();
            default:
                return new Outcome.Deliver();
        }
    }
}

/// <summary>What the relay reads off a request to decide where it may go.</summary>
public static class PoolRequest
{
    /// The one request worth moving; count_tokens and everything under /api/
    /// stay with the account that sent them.
    public static bool IsInference(string method, string target) =>
        method == "POST" && target.Split('?', 2)[0] == "/v1/messages";

    public static readonly byte[] ThreadMissing = "thread_not_found"u8.ToArray();
    public static readonly string[] ReasoningTravels = ["claude-opus-5-5"];

    public sealed record Routing
    {
        public bool MustStayWithSender { get; init; } = true;
        public string? Model { get; init; }
        public bool CarriesBoundReasoning { get; init; }
        public bool CarriesThread { get; init; }
        public bool ContinuesThread { get; init; }
        public bool StartsConversation { get; init; }
        public bool StartsTurn { get; init; }
    }

    // Tool schemas can include examples of uploads without referring to a file.
    private static bool NamesFile(JsonElement value)
    {
        if (value.ValueKind == JsonValueKind.Array)
        {
            foreach (var child in value.EnumerateArray())
                if (NamesFile(child)) return true;
        }
        else if (value.ValueKind == JsonValueKind.Object)
        {
            foreach (var property in value.EnumerateObject())
            {
                if (property.NameEquals("file_id") && property.Value.ValueKind == JsonValueKind.String) return true;
                if (!property.NameEquals("input_schema") && NamesFile(property.Value)) return true;
            }
        }
        return false;
    }

    // Only the envelope names the model, thread and container. A tool in the
    // history can have any of the same keys.
    public static Routing Inspect(byte[] body, string? contentEncoding = null, bool atPiDoor = false)
    {
        if (!string.IsNullOrEmpty(contentEncoding) && !contentEncoding.Equals("identity", StringComparison.OrdinalIgnoreCase)) return new();
        try
        {
            using var doc = JsonDocument.Parse(body);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return new();
            static JsonElement Field(JsonElement obj, string key) =>
                obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(key, out var value) ? value : default;
            static string? Text(JsonElement obj, string key) =>
                Field(obj, key) is { ValueKind: JsonValueKind.String } value ? value.GetString() : null;

            var model = Text(root, "model");
            var container = Field(root, "container");
            var servers = Field(root, "mcp_servers");
            var thread = Field(root, "thread");
            var threaded = thread.ValueKind == JsonValueKind.Object;
            var reasoning = false;
            var starts = true;
            var prompted = false;
            if (Field(root, "messages") is { ValueKind: JsonValueKind.Array } messages)
            {
                foreach (var message in messages.EnumerateArray())
                {
                    var role = Text(message, "role");
                    if (role == "assistant") starts = false;
                    var toolResult = false;
                    if (Field(message, "content") is { ValueKind: JsonValueKind.Array } blocks)
                        foreach (var block in blocks.EnumerateArray())
                        {
                            var type = Text(block, "type");
                            if (type is "thinking" or "redacted_thinking") reasoning = true;
                            if (type == "tool_result") toolResult = true;
                        }
                    if (role == "user") prompted = threaded && !toolResult;
                }
            }

            return new Routing
            {
                MustStayWithSender = atPiDoor && !PiDoor.Shaped(root)
                    || container.ValueKind == JsonValueKind.String && !container.ValueEquals("")
                    || Field(container, "id").ValueKind == JsonValueKind.String
                    || servers.ValueKind == JsonValueKind.Array && servers.GetArrayLength() > 0 && servers[0].ValueKind == JsonValueKind.Object
                    || NamesFile(root),
                Model = model,
                CarriesBoundReasoning = reasoning && (model == null || !ReasoningTravels.Any(name => model.StartsWith(name, StringComparison.Ordinal))),
                CarriesThread = threaded,
                ContinuesThread = Text(thread, "type") == "continue",
                StartsConversation = starts,
                StartsTurn = prompted,
            };
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { return new(); }
    }

    public static bool MustStayWithSender(byte[] body, string? contentEncoding) => Inspect(body, contentEncoding).MustStayWithSender;
    public static bool CarriesBoundReasoning(byte[] body) => Inspect(body).CarriesBoundReasoning;
    public static bool ContinuesThread(byte[] body) => Inspect(body).ContinuesThread;
    public static bool CarriesThread(byte[] body) => Inspect(body).CarriesThread;
    public static bool StartsConversation(byte[] body) => Inspect(body).StartsConversation;
    public static bool StartsTurn(byte[] body) => Inspect(body).StartsTurn;
    public static string? Model(byte[] body) => Inspect(body).Model;

    public static string? Family(string? model) => string.IsNullOrWhiteSpace(model) ? null :
        model.ToLowerInvariant().Split('-', StringSplitOptions.RemoveEmptyEntries)
            .FirstOrDefault(part => part != "claude" && char.IsLetter(part[0])) ?? model.ToLowerInvariant();

    public static bool WantsCredits(byte[] body)
    {
        try
        {
            using var doc = JsonDocument.Parse(body);
            if (doc.RootElement.ValueKind != JsonValueKind.Object || !doc.RootElement.TryGetProperty("error", out var error)
                || error.ValueKind != JsonValueKind.Object) return false;
            if (error.TryGetProperty("details", out var details) && details.ValueKind == JsonValueKind.Object
                && details.TryGetProperty("error_code", out var code) && code.ValueKind == JsonValueKind.String
                && code.GetString() == "credits_required") return true;
            if (!error.TryGetProperty("message", out var message) || message.ValueKind != JsonValueKind.String) return false;
            var reason = message.GetString()!;
            return reason.Contains("usage credits are required", StringComparison.OrdinalIgnoreCase)
                || reason.Contains("extra usage is required", StringComparison.OrdinalIgnoreCase);
        }
        catch (JsonException) { return false; }
    }

    public static string? Bearer(IReadOnlyList<(string Name, string Value)> headers)
    {
        var value = headers.FirstOrDefault(h => h.Name.Equals("authorization", StringComparison.OrdinalIgnoreCase)).Value;
        if (value is null || value.Length <= 7 || !value[..7].Equals("bearer ", StringComparison.OrdinalIgnoreCase)) return null;
        return value[7..].Trim();
    }

    /// Tokens are known by digest, so the relay can say whose a request is
    /// without holding tokens it was not handed to lend.
    public static string Digest(string token) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(token)));
}
