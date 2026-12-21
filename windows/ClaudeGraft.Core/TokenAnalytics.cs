using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ClaudeGraft.Core;

public sealed record TokenAnswer(string Id, string Request, string Session, string? Entrypoint,
    DateTimeOffset At, string Model, bool Fast, long Input, long Output, long Write5m, long Write1h, long Read)
{
    public long Total => Input + Output + Write5m + Write1h + Read;

    public static TokenAnswer? Parse(string line, string session)
    {
        if (!line.Contains("\"usage\"", StringComparison.Ordinal)) return null;
        try
        {
            using var document = JsonDocument.Parse(line);
            var root = document.RootElement;
            var message = Field(root, "message");
            var usage = Field(message, "usage");
            if (Text(root, "type") != "assistant" || Text(message, "model") == "<synthetic>" ||
                !Field(root, "timestamp").TryGetDateTimeOffset(out var at)) return null;
            var id = Text(message, "id") ?? Text(root, "uuid");
            if (id is null) return null;
            var writes = Number(usage, "cache_creation_input_tokens");
            var longer = Math.Min(writes, Number(Field(usage, "cache_creation"), "ephemeral_1h_input_tokens"));
            var entry = new TokenAnswer(id, Text(root, "requestId") ?? "", session, Text(root, "entrypoint"), at,
                Text(message, "model") ?? "", Text(usage, "speed") == "fast", Number(usage, "input_tokens"),
                Number(usage, "output_tokens"), writes - longer, longer, Number(usage, "cache_read_input_tokens"));
            return entry.Total > 0 ? entry : null;
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { return null; }
    }

    private static JsonElement Field(JsonElement item, string key) =>
        item.ValueKind == JsonValueKind.Object && item.TryGetProperty(key, out var value) ? value : default;
    private static string? Text(JsonElement item, string key) =>
        Field(item, key) is { ValueKind: JsonValueKind.String } value ? value.GetString() : null;
    private static long Number(JsonElement item, string key) =>
        Field(item, key) is { ValueKind: JsonValueKind.Number } value && value.TryGetInt64(out var n) ? Math.Max(0, n) : 0;

    public string ModelKey
    {
        get
        {
            var lower = Model.ToLowerInvariant();
            var start = lower.IndexOf("claude-", StringComparison.Ordinal);
            if (start < 0) return Model;
            var name = lower[(start + 7)..].Split('@', '[', ':')[0];
            var pieces = Regex.Replace(name, @"-\d{8}(?=-|$)|-v\d+$", "").Split('-').ToList();
            var family = pieces.FindIndex(p => p.Any(char.IsLetter));
            if (family > 0) { var word = pieces[family]; pieces.RemoveAt(family); pieces.Insert(0, word); }
            return string.Join("-", pieces);
        }
    }

    /// `Opus 5.5`; a model from another provider keeps its own name.
    public string DisplayName
    {
        get
        {
            if (!Model.Contains("claude-", StringComparison.OrdinalIgnoreCase)) return Model;
            var pieces = ModelKey.Split('-', StringSplitOptions.RemoveEmptyEntries);
            if (pieces.Length == 0) return Model;
            var family = char.ToUpperInvariant(pieces[0][0]) + pieces[0][1..];
            return pieces.Length == 1 ? family : family + " " + string.Join(".", pieces[1..]);
        }
    }

    public decimal? ApiCost()
    {
        var model = ModelKey;
        (decimal input, decimal output, decimal read)? rate = model switch
        {
            "fable-5-2" or "mythos-5-2" => (8, 40, .2m),
            "fable-5-1" or "mythos-5-1" => (10, 50, .25m),
            "fable-5" or "mythos-5" => (10, 50, 1),
            "opus-5-6" or "opus-5-5" => (4, 20, .2m),
            "opus-5" or "opus-4-8" or "opus-4-7" or "opus-4-6" or "opus-4-5" => (5, 25, .5m),
            "opus-4-1" or "opus-4" => (15, 75, 1.5m),
            "sonnet-5-6" or "sonnet-5-5" => (2, 10, .1m),
            "sonnet-5" => (2, 10, .2m),
            "sonnet-4-6" or "sonnet-4-5" or "sonnet-4" or "sonnet-3-7" => (3, 15, .3m),
            "haiku-5-5" => (.1m, .5m, .01m),
            "haiku-4-5" => (1, 5, .1m),
            "haiku-3-5" => (.8m, 4, .08m),
            _ => null
        };
        if (rate is not { } r) return null;
        var factor = Fast && model is ("opus-5-6" or "opus-5-5" or "opus-5" or "opus-4-8" or "fable-5-2" or "mythos-5-2") ? 2 : 1;
        if (model == "haiku-5-5" && Total - Output > 100_000) factor *= 5;
        return factor * ((Input + 1.25m * Write5m + 2m * Write1h) * r.input + Output * r.output + Read * r.read) / 1_000_000m;
    }
}

public static class TokenAnalytics
{
    public sealed record FileEntries(long Size, long Consumed, DateTime Modified, DateTime Created, List<TokenAnswer> Answers);
    public sealed record Cache(Dictionary<string, FileEntries> Files, Dictionary<string, string> Holders);
    public sealed record Row(TokenAnswer Answer, TokenAccount Account);

    private static readonly object Gate = new();

    public static List<Row> Read(IReadOnlyList<PoolSession> sessions)
    {
        lock (Gate)
        {
            var path = Path.Combine(GraftPaths.OwnData, "token-usage.json");
            Cache prior;
            try { prior = JsonSerializer.Deserialize<Cache>(File.ReadAllBytes(path)) ?? new([], []); }
            catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { prior = new([], []); }
            var files = new Dictionary<string, FileEntries>(StringComparer.OrdinalIgnoreCase);
            var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true,
                AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.Hidden };
            if (Directory.Exists(GraftPaths.ClaudeProjects))
                foreach (var file in Directory.EnumerateFiles(GraftPaths.ClaudeProjects, "*.jsonl", options))
                {
                    prior.Files.TryGetValue(file, out var old);
                    try { files[file] = ReadFile(file, old); }
                    catch (Exception e) when (e is IOException or UnauthorizedAccessException) { if (old != null) files[file] = old; }
                }

            var accounts = AccountKeys();
            var keyed = accounts.Values.ToHashSet();
            bool changed = files.Count != prior.Files.Count || files.Any(kv => !ReferenceEquals(prior.Files.GetValueOrDefault(kv.Key), kv.Value));
            foreach (var session in sessions)
                if (session.ServedBy is string key && accounts.GetValueOrDefault(key, key) is string holder && prior.Holders.GetValueOrDefault(session.Id) != holder)
                {
                    prior.Holders[session.Id] = holder;
                    changed = true;
                }
            try
            {
                if (changed)
                {
                    Directory.CreateDirectory(GraftPaths.OwnData);
                    AtomicWrite.Bytes(path, JsonSerializer.SerializeToUtf8Bytes(new Cache(files, prior.Holders)));
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            var records = new Dictionary<string, string>();
            foreach (var profile in Graft.SessionStoreProfiles())
            {
                var store = Path.Combine(profile, "claude-code-sessions");
                if (!Directory.Exists(store)) continue;
                foreach (var record in Directory.EnumerateFiles(store, "local_*.json", options))
                {
                    var parts = Path.GetRelativePath(store, record).Split(Path.DirectorySeparatorChar);
                    if (parts.Length != 3 || parts.Any(p => p.EndsWith(Graft.StashSuffix)) || GraftPaths.NonAccountStoreItems.Contains(parts[0])) continue;
                    var ids = Graft.SessionsOfRecord(record);
                    var scoped = (parts[0] + "/" + parts[1]).ToLowerInvariant();
                    var recorded = keyed.Contains(scoped) ? scoped : parts[0];
                    if (ids.CliSessionId != null) records.TryAdd(ids.CliSessionId, recorded);
                    foreach (var id in ids.Prior) records.TryAdd(id, recorded);
                }
            }
            var cli = BorrowerAccount.CommandLine();
            var scopedLogin = cli is null ? null : (cli.Id + "/" + cli.Organization).ToLowerInvariant();
            var login = scopedLogin is not null && keyed.Contains(scopedLogin) ? scopedLogin : Graft.CommandLineLogin()?.Account;
            return Unique(files.Values).Select(a => new Row(a, Attribute(a, prior.Holders, records, login))).ToList();
        }
    }

    /// What each Claude and saved account is counted under: its account, with the organization
    /// once the same address is signed in to more than one.
    public static Dictionary<string, string> AccountKeys()
    {
        var identities = new Dictionary<string, Allowance?>();
        foreach (var profile in new ShortcutStore().Shortcuts)
            identities[profile.Id.ToString()] = Allowance.ForProfile(profile.ProfileDir);
        identities[UsageSharing.MainKey] = Allowance.ForProfile(GraftPaths.DefaultProfile);
        foreach (var account in PoolAccounts.Load()) identities[account.Id] = Allowance.For(account.AccountUuid, account.OrganizationUuid);
        return Allowance.Keys(identities);
    }

    /// Whose answer it was, by the first of these that knows: another provider's Claude, the holder
    /// shared usage last gave the conversation to, its session record, and for a terminal the login.
    public static TokenAccount Attribute(TokenAnswer answer, IReadOnlyDictionary<string, string> holders,
        IReadOnlyDictionary<string, string> records, string? login)
    {
        if (answer.Entrypoint == "claude-desktop-3p") return TokenAccount.OtherProvider;
        var id = holders.GetValueOrDefault(answer.Session) ?? records.GetValueOrDefault(answer.Session) ??
            (answer.Entrypoint != null && !answer.Entrypoint.StartsWith("claude-desktop") ? login : null);
        return id is null ? TokenAccount.Unknown : TokenAccount.Of(id);
    }

    public static IEnumerable<TokenAnswer> Unique(IEnumerable<FileEntries> files) =>
        files.OrderBy(f => f.Created).SelectMany(f => f.Answers).GroupBy(a => (a.Id, a.Request)).Select(g => g.MaxBy(a => a.Output)!);

    public static FileEntries ReadFile(string file, FileEntries? old)
    {
        var info = new FileInfo(file);
        if (old != null && info.Length == old.Size && info.LastWriteTimeUtc == old.Modified && info.CreationTimeUtc == old.Created) return old;
        using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var end = stream.Length;
        var extend = old != null && old.Created == info.CreationTimeUtc && end > old.Size;
        var entries = extend ? new List<TokenAnswer>(old!.Answers) : [];
        var consumed = extend ? old!.Consumed : 0;
        stream.Position = consumed;
        var parent = info.Directory!;
        var session = parent.Name == "subagents" ? parent.Parent!.Name : Path.GetFileNameWithoutExtension(file);
        var buffer = new byte[65536];
        using var line = new MemoryStream();
        while (stream.Position < end)
        {
            var count = stream.Read(buffer, 0, (int)Math.Min(buffer.Length, end - stream.Position));
            if (count == 0) break;
            var start = 0;
            for (var i = 0; i < count; i++)
            {
                if (buffer[i] != (byte)'\n') continue;
                line.Write(buffer, start, i - start);
                var bytes = line.GetBuffer().AsSpan(0, (int)line.Length);
                if (bytes.IndexOf("\"usage\""u8) >= 0 && TokenAnswer.Parse(Encoding.UTF8.GetString(bytes), session) is { } answer) entries.Add(answer);
                consumed += line.Length + 1;
                line.SetLength(0);
                start = i + 1;
            }
            line.Write(buffer, start, count - start);
        }
        return new(end, consumed, info.LastWriteTimeUtc, info.CreationTimeUtc, entries);
    }
}
