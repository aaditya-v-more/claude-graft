using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class TokenReportTests
{
    private static readonly TimeZoneInfo West = TimeZoneInfo.CreateCustomTimeZone("test", TimeSpan.FromHours(-5), "test", "test");
    private static readonly DateTimeOffset Morning = new(2026, 11, 24, 1, 0, 0, TimeSpan.Zero);

    private static TokenAnswer Answer(string model = "claude-haiku-4-5", long input = 1_000_000, string session = "s", DateTimeOffset? at = null) =>
        new("id", "request", session, null, at ?? Morning, model, false, input, 0, 0, 0, 0);

    [Fact(DisplayName = "the report groups API cost by local day and account and keeps unpriced answers at zero")]
    public void DailyTotals()
    {
        var work = TokenAccount.Of("work");
        var personal = TokenAccount.Of("personal");
        var report = TokenReport.Make([new(Answer(), work), new(Answer(), work), new(Answer(model: "other"), personal),
            new(Answer(at: Morning.AddHours(5)), work)], null, West);
        Assert.Equal(2m, report.Days.Single(d => d.Day == new DateOnly(2026, 11, 23) && d.Account == work).Totals.Cost);
        Assert.Equal(0m, report.Days.Single(d => d.Day == new DateOnly(2026, 11, 23) && d.Account == personal).Totals.Cost);
        Assert.Equal(1m, report.Days.Single(d => d.Day == new DateOnly(2026, 11, 24)).Totals.Cost);
    }

    [Fact(DisplayName = "a report leaves out the days before its start and counts each session once")]
    public void PeriodsAndSessions()
    {
        var account = TokenAccount.Of("a");
        var rows = new[] { new TokenAnalytics.Row(Answer(), account), new(Answer(at: Morning.AddDays(3)), account), new(Answer(at: Morning.AddDays(3)), account) };
        var report = TokenReport.Make(rows, new DateOnly(2026, 11, 24), West);
        Assert.Equal(2, report.Total.Answers);
        Assert.Equal(1, report.Sessions);
        Assert.Equal(new DateOnly(2026, 11, 24), TokenReport.Start(TokenPeriod.Today, Morning.AddDays(1), West));
        Assert.Equal(new DateOnly(2026, 11, 18), TokenReport.Start(TokenPeriod.Week, Morning.AddDays(1), West));
        Assert.Equal(new DateOnly(2026, 10, 26), TokenReport.Start(TokenPeriod.Month, Morning.AddDays(1), West));
        Assert.Null(TokenReport.Start(TokenPeriod.All, Morning, West));
    }

    [Fact(DisplayName = "accounts and models come dearest first, then by tokens, with models under their display names")]
    public void RowOrder()
    {
        var report = TokenReport.Make([new(Answer("claude-haiku-4-5", 1_000_000), TokenAccount.Of("cheap")),
            new(Answer("claude-opus-5-5", 1_000_000), TokenAccount.Of("dear")),
            new(Answer("some-local-model", 5_000_000), TokenAccount.Of("free")),
            new(Answer("some-local-model", 1), TokenAccount.OtherProvider)], null, TimeZoneInfo.Utc);
        Assert.Equal(["Opus 5.5", "Haiku 4.5", "some-local-model"], report.Models.Select(m => m.Model));
        Assert.Equal(["dear", "cheap", "free"], report.Accounts.Where(a => a.Account.Kind == TokenAccountKind.Account).Select(a => a.Account.Id));
        Assert.Equal(5_000_001, report.Total.Unpriced);
    }

    [Theory(DisplayName = "a model shows as its family and version, and another provider's keeps its own name")]
    [InlineData("claude-opus-5-5", "Opus 5.5")]
    [InlineData("claude-haiku-4-5-20251001", "Haiku 4.5")]
    [InlineData("us.anthropic.claude-sonnet-4-5-v1:0", "Sonnet 4.5")]
    [InlineData("claude-3-5-haiku-20241022", "Haiku 3.5")]
    [InlineData("claude-fable-5", "Fable 5")]
    [InlineData("gpt-5", "gpt-5")]
    public void ModelNames(string model, string shown) => Assert.Equal(shown, Answer(model).DisplayName);

    [Theory(DisplayName = "Opus 5.6 and Sonnet 5.6 cost what the API charges for them")]
    [InlineData("claude-opus-5-6", false, 24.2)]
    [InlineData("claude-opus-5-6", true, 48.4)]
    [InlineData("claude-sonnet-5-6", false, 12.1)]
    public void LatestPrices(string model, bool fast, double dollars) =>
        Assert.Equal((decimal)dollars, (Answer(model) with { Fast = fast, Input = 1_000_000, Output = 1_000_000, Read = 1_000_000 }).ApiCost());

    [Theory(DisplayName = "token counts read in compact notation with at most one fraction digit")]
    [InlineData(0, "0")]
    [InlineData(999, "999")]
    [InlineData(1_000, "1K")]
    [InlineData(15_000, "15K")]
    [InlineData(1_234, "1.2K")]
    [InlineData(999_950, "1M")]
    [InlineData(1_200_000, "1.2M")]
    [InlineData(3_400_000_000, "3.4B")]
    public void CompactTokens(long count, string shown) => Assert.Equal(shown, TokenText.Tokens(count, new("en-US")));

    [Fact(DisplayName = "compact token counts use Russian words when the page speaks Russian")]
    public void CompactTokensInRussian()
    {
        using var russian = L10n.Speaking(L10n.Russian);
        Assert.Equal("1,2 млн", TokenText.Tokens(1_200_000, new("ru-RU")));
    }

    [Theory(DisplayName = "dollars take two digits, or up to three below a dollar, and say US$ where the local money is a dollar too")]
    [InlineData("en-US", 0, "$0.00")]
    [InlineData("en-US", 12.5, "$12.50")]
    [InlineData("en-US", 1234.567, "$1,234.57")]
    [InlineData("en-US", 0.5, "$0.50")]
    [InlineData("en-US", 0.1234, "$0.123")]
    [InlineData("en-AU", 3, "US$3.00")]
    [InlineData("ru-RU", 1234.5, "1 234,50 $")]
    public void Dollars(string culture, double amount, string shown) => Assert.Equal(shown, TokenText.Dollars((decimal)amount, new(culture)));

    [Fact(DisplayName = "the summary names the sessions, the cache share when there is a prompt, and the unpriced tokens when there are any")]
    public void SummaryLine()
    {
        var cached = TokenReport.Make([new(Answer("claude-opus-5-5") with { Read = 1_000_000 }, TokenAccount.Of("a"))], null, TimeZoneInfo.Utc);
        Assert.Equal("Sessions: 1 · From the cache: 50%", TokenText.Summary(cached, new("en-US")));
        var unpriced = TokenReport.Make([new(Answer("local", 2_000), TokenAccount.Unknown)], null, TimeZoneInfo.Utc);
        Assert.Equal("Sessions: 1 · From the cache: 0% · Not priced: 2K", TokenText.Summary(unpriced, new("en-US")));
        Assert.Equal("Sessions: 0", TokenText.Summary(new TokenReport(), new("en-US")));
    }

    private static PoolAccount Pool(string id, string? uuid, string? email) => new() { Id = id, AccountUuid = uuid, Email = email, Sealed = "" };

    [Fact(DisplayName = "Claudes on one account share a row's name, a signed-in account is named by its address and a stranger by its id")]
    public void AccountNaming()
    {
        var names = new TokenAccountNames(
            [new("main", "Claude", "u1"), new("k2", "Work", "u1"), new("k3", "Home", "u3")],
            [Pool("account:x", "u4", "me@example.com"), Pool("account:y", "u3", "home@example.com")],
            key => key == "account:x" ? "graphite" : "blue");
        Assert.Equal("Claude, Work", names.Name(TokenAccount.Of("u1")));
        Assert.Equal("me@example.com", names.Name(TokenAccount.Of("u4")));
        Assert.Equal("Account 12345678", names.Name(TokenAccount.Of("1234567890abcdef")));
        Assert.Equal("Other providers", names.Name(TokenAccount.OtherProvider));
        Assert.Equal("Not matched to an account", names.Name(TokenAccount.Unknown));
        Assert.Equal("home@example.com", names.Detail(TokenAccount.Of("u3")));
        Assert.Null(names.Detail(TokenAccount.Of("u4")));
        Assert.Null(names.Detail(TokenAccount.Of("u1")));
        Assert.Equal("graphite", names.Preset(TokenAccount.Of("u4")));
        Assert.Equal("blue", names.Preset(TokenAccount.Of("u1")));
        Assert.Null(names.Preset(TokenAccount.Of("nobody")));
        Assert.Null(names.Preset(TokenAccount.OtherProvider));
    }

    [Fact(DisplayName = "an answer goes to another provider, the last holder, its record or the terminal's login, and otherwise to none")]
    public void Attribution()
    {
        var holders = new Dictionary<string, string> { ["held"] = "h" };
        var records = new Dictionary<string, string> { ["recorded"] = "r", ["held"] = "r" };
        TokenAccount Of(string session, string? entrypoint) =>
            TokenAnalytics.Attribute(Answer(session: session) with { Entrypoint = entrypoint }, holders, records, "login");
        Assert.Equal(TokenAccount.OtherProvider, Of("held", "claude-desktop-3p"));
        Assert.Equal(TokenAccount.Of("h"), Of("held", "claude-desktop"));
        Assert.Equal(TokenAccount.Of("r"), Of("recorded", "claude-desktop"));
        Assert.Equal(TokenAccount.Of("login"), Of("other", "cli"));
        Assert.Equal(TokenAccount.Unknown, Of("other", "claude-desktop"));
    }

    [Fact(DisplayName = "colours that share a hue share an accent, and an unknown preset wears Claude's own")]
    public void PresetAccents()
    {
        Assert.Equal(8, IconPreset.All.Select(IconPreset.Accent).Distinct().Count());
        Assert.Equal(IconPreset.Accent("blue"), IconPreset.Accent("work"));
        Assert.Equal(IconPreset.Accent("original"), IconPreset.Accent("no such preset"));
    }
}
