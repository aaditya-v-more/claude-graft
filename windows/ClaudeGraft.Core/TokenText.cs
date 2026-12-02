using System.Globalization;

namespace ClaudeGraft.Core;

/// <summary>The words and figures of the Analytics page, as the Mac's page writes them.</summary>
public static class TokenText
{
    public static readonly DateTime PricesAsOf = new(2026, 11, 1);

    public static string Explanation => L10n.Format(
        "Counted from the transcripts Claude Code keeps on this PC: the Code tab of every Claude, and Claude Code in a terminal. The Chat tab writes none, so it is not counted.\n\nEach conversation goes under the account that answered it: where Claudes share usage, the one that answered it last; otherwise the account of the Claude whose sidebar lists it; and outside Claude, the account Claude Code is signed in to.\n\nAPI equivalent is what the same tokens would cost at Anthropic's API prices of {0}, not what a plan charges. Other providers' models are counted but not priced.",
        PricesAsOf.ToString("MMMM yyyy", L10n.Language == L10n.Russian ? new CultureInfo("ru-RU") : CultureInfo.CurrentCulture));

    public static string Summary(TokenReport report, CultureInfo? culture = null)
    {
        var parts = new List<string> { L10n.Format("Sessions: {0:N0}", report.Sessions) };
        if (report.Total.CacheShare is { } share) parts.Add(L10n.Format("From the cache: {0:P0}", share));
        if (report.Total.Unpriced > 0) parts.Add(L10n.Format("Not priced: {0}", Tokens(report.Total.Unpriced, culture)));
        return string.Join(" · ", parts);
    }

    private static readonly (long Size, string English, string Russian)[] Scales =
        [(1_000, "K", " тыс."), (1_000_000, "M", " млн"), (1_000_000_000, "B", " млрд"), (1_000_000_000_000, "T", " трлн")];

    /// 1.2M, 15K, 999: at most one fraction digit, and 999,950 is 1M rather than 1000K.
    public static string Tokens(long count, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        if (count < 1_000) return count.ToString("0", culture);
        var scale = Scales.Length - 1;
        while (Scales[scale].Size > count) scale--;
        var value = Math.Round(count / (double)Scales[scale].Size, 1, MidpointRounding.ToEven);
        if (value >= 1_000 && scale < Scales.Length - 1) value = Math.Round(count / (double)Scales[++scale].Size, 1, MidpointRounding.ToEven);
        return value.ToString("0.#", culture) + (L10n.Language == L10n.Russian ? Scales[scale].Russian : Scales[scale].English);
    }

    /// US dollars in the reader's number format, two digits, or up to three below a dollar.
    public static string Dollars(decimal amount, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        var format = culture.NumberFormat;
        var number = amount.ToString(amount > 0 && amount < 1 ? "#,##0.00#" : "#,##0.00", format);
        var symbol = Symbol(culture);
        return format.CurrencyPositivePattern switch
        {
            0 => symbol + number,
            1 => number + symbol,
            2 => symbol + " " + number,
            _ => number + " " + symbol,
        };
    }

    // Where the local money is also called a dollar, US$ says which one this is.
    private static string Symbol(CultureInfo culture)
    {
        try
        {
            var region = new RegionInfo(culture.Name);
            return region.ISOCurrencySymbol != "USD" && region.CurrencySymbol.EndsWith('$') ? "US$" : "$";
        }
        catch (ArgumentException) { return "$"; }
    }

    /// An axis label for the day: its month and day, without the year.
    public static string Day(DateOnly day, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        return day.ToString(culture.DateTimeFormat.MonthDayPattern.Replace("MMMM", "MMM"), culture);
    }
}

/// <summary>
/// Names an account for the page as the Claudes on this PC know it: two Claudes on one
/// account share a row, an account signed in here is named by its address, and one nothing
/// here knows is shown by the start of its id.
/// </summary>
public sealed class TokenAccountNames(IReadOnlyList<TokenAccountNames.Claude> claudes, IReadOnlyList<PoolAccount> accounts,
    Func<string, string> presetOf)
{
    public sealed record Claude(string Key, string Name, string? AccountUuid);

    private IEnumerable<Claude> On(string id) => claudes.Where(c => c.Key == id || c.AccountUuid == id);
    private PoolAccount? SignedIn(string id) => accounts.FirstOrDefault(a => a.Id == id || a.AccountUuid == id);

    public string Name(TokenAccount account)
    {
        switch (account.Kind)
        {
            case TokenAccountKind.OtherProvider: return L10n.Text("Other providers");
            case TokenAccountKind.Unknown: return L10n.Text("Not matched to an account");
        }
        var id = account.Id!;
        var named = On(id).Select(c => c.Name).ToList();
        if (named.Count > 0) return string.Join(", ", named);
        if (SignedIn(id) is { } signedIn) return signedIn.Title(accounts);
        return L10n.Format("Account {0}", id.Length > 8 ? id[..8] : id);
    }

    public string? Detail(TokenAccount account)
    {
        if (account.Kind != TokenAccountKind.Account) return null;
        var uuid = On(account.Id!).FirstOrDefault()?.AccountUuid ?? account.Id!;
        var address = (SignedIn(account.Id!) ?? accounts.FirstOrDefault(a => a.AccountUuid == uuid))?.Email;
        return address is null || address == Name(account) ? null : address;
    }

    /// The preset of the colour it wears, or null for an account that is no one's.
    public string? Preset(TokenAccount account)
    {
        if (account.Kind != TokenAccountKind.Account) return null;
        var key = On(account.Id!).FirstOrDefault()?.Key ?? SignedIn(account.Id!)?.Id;
        return key is null ? null : presetOf(key);
    }
}
