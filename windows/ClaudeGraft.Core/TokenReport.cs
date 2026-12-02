namespace ClaudeGraft.Core;

public enum TokenAccountKind { Unknown, Account, OtherProvider }

/// <summary>Who paid for a conversation: an account's uuid, or the key of a Claude whose account is not known.</summary>
public readonly record struct TokenAccount(TokenAccountKind Kind, string? Id = null)
{
    public static readonly TokenAccount Unknown = new(TokenAccountKind.Unknown);
    public static readonly TokenAccount OtherProvider = new(TokenAccountKind.OtherProvider);
    public static TokenAccount Of(string id) => new(TokenAccountKind.Account, id);
}

public sealed class TokenTotals
{
    public long Input { get; private set; }
    public long Output { get; private set; }
    public long CacheWrite { get; private set; }
    public long CacheRead { get; private set; }
    public decimal Cost { get; private set; }
    /// Tokens from models with no price here, left out of the cost.
    public long Unpriced { get; private set; }
    public int Answers { get; private set; }

    public long Prompt => Input + CacheWrite + CacheRead;
    public long Total => Prompt + Output;
    public double? CacheShare => Prompt > 0 ? (double)CacheRead / Prompt : null;

    public void Add(TokenAnswer answer)
    {
        Input += answer.Input;
        Output += answer.Output;
        CacheWrite += answer.Write5m + answer.Write1h;
        CacheRead += answer.Read;
        Answers++;
        if (answer.ApiCost() is { } cost) Cost += cost;
        else Unpriced += answer.Total;
    }
}

public enum TokenPeriod { Today, Week, Month, All }

public sealed record TokenAccountLine(TokenAccount Account, TokenTotals Totals);
public sealed record TokenModelLine(string Model, TokenTotals Totals);
public sealed record TokenDayLine(DateOnly Day, TokenAccount Account, TokenTotals Totals);

public sealed class TokenReport
{
    public TokenTotals Total { get; } = new();
    public IReadOnlyList<TokenAccountLine> Accounts { get; private set; } = [];
    public IReadOnlyList<TokenModelLine> Models { get; private set; } = [];
    public IReadOnlyList<TokenDayLine> Days { get; private set; } = [];
    public int Sessions { get; private set; }

    /// The first local day a period counts, or null for all of it.
    public static DateOnly? Start(TokenPeriod period, DateTimeOffset now, TimeZoneInfo zone)
    {
        var today = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(now, zone).DateTime);
        return period switch
        {
            TokenPeriod.Today => today,
            TokenPeriod.Week => today.AddDays(-6),
            TokenPeriod.Month => today.AddDays(-29),
            _ => null,
        };
    }

    public static TokenReport Make(IEnumerable<TokenAnalytics.Row> rows, DateOnly? since, TimeZoneInfo zone)
    {
        var report = new TokenReport();
        var accounts = new Dictionary<TokenAccount, TokenTotals>();
        var models = new Dictionary<string, TokenTotals>();
        var days = new Dictionary<DateOnly, Dictionary<TokenAccount, TokenTotals>>();
        var sessions = new HashSet<string>();
        foreach (var (answer, account) in rows)
        {
            var day = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(answer.At, zone).DateTime);
            if (since is { } start && day < start) continue;
            report.Total.Add(answer);
            Totals(accounts, account).Add(answer);
            Totals(models, answer.DisplayName).Add(answer);
            Totals(days.TryGetValue(day, out var inDay) ? inDay : days[day] = [], account).Add(answer);
            sessions.Add(answer.Session);
        }
        // Dearest first, then the busier, then by name so equal rows keep one order.
        static int Order(TokenTotals a, TokenTotals b) => a.Cost != b.Cost ? b.Cost.CompareTo(a.Cost) : b.Total.CompareTo(a.Total);
        report.Accounts = accounts.Select(a => new TokenAccountLine(a.Key, a.Value))
            .OrderBy(a => a, Comparer<TokenAccountLine>.Create((a, b) => Order(a.Totals, b.Totals)))
            .ThenBy(a => a.Account.Kind).ThenBy(a => a.Account.Id, StringComparer.Ordinal).ToList();
        report.Models = models.Select(m => new TokenModelLine(m.Key, m.Value))
            .OrderBy(m => m, Comparer<TokenModelLine>.Create((a, b) => Order(a.Totals, b.Totals)))
            .ThenBy(m => m.Model, StringComparer.Ordinal).ToList();
        var rank = report.Accounts.Select((a, i) => (a.Account, i)).ToDictionary(p => p.Account, p => p.i);
        report.Days = days.OrderBy(d => d.Key).SelectMany(d => d.Value.OrderBy(a => rank[a.Key])
            .Select(a => new TokenDayLine(d.Key, a.Key, a.Value))).ToList();
        report.Sessions = sessions.Count;
        return report;
    }

    private static TokenTotals Totals<TKey>(Dictionary<TKey, TokenTotals> into, TKey key) where TKey : notnull =>
        into.TryGetValue(key, out var held) ? held : into[key] = new();
}
