using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

[Collection("GlobalState")]
public sealed class SharedAllowanceTests : IDisposable
{
    private static readonly DateTimeOffset Now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
    private readonly TempDir _temp = new();

    public SharedAllowanceTests() => GraftPaths.ProfilesRootOverride = _temp.Dir("profiles");
    public void Dispose() { GraftPaths.ProfilesRootOverride = null; _temp.Dispose(); }

    [Fact(DisplayName = "an older sharing file keeps the usual limits; setting a target follows the allowance, not its name")]
    public void WeeklySetting()
    {
        Directory.CreateDirectory(GraftPaths.OwnData);
        File.WriteAllText(UsageSharing.File, """{"order":["main"],"lenders":{"main":["other"]}}""");
        var sharing = UsageSharing.Read();
        var home = new PoolMember { Id = "main", Account = "User", Organization = "Team" };
        var alias = new PoolMember { Id = "account:1", Account = "user", Organization = "TEAM" };
        var other = alias with { Organization = "personal" };
        Assert.Equal(99, sharing.WeeklyTarget(home.AccountKey));
        sharing.WithWeeklyTarget(home.AccountKey, 90).WithWeeklyTarget(other.AccountKey, 50).Save();
        var saved = UsageSharing.Read();
        Assert.Equal(90, saved.WeeklyTarget(alias.AccountKey));
        Assert.Equal(50, saved.WeeklyTarget(other.AccountKey));
        Assert.Equal("other", Assert.Single(saved.Lenders["main"]));
        Assert.Equal("main", Assert.Single(saved.Order));
        Assert.DoesNotContain(alias.AccountKey, saved.WithWeeklyTarget(home.AccountKey, 99).WeeklyTargets.Keys);
        Assert.Throws<ArgumentOutOfRangeException>(() => saved.WithWeeklyTarget(home.AccountKey, 49));
        Assert.Throws<ArgumentOutOfRangeException>(() => saved.WithWeeklyTarget(home.AccountKey, 100));
    }

    [Fact(DisplayName = "a Claude's own account answers it until turned off, for that Claude alone, and again once it draws on nobody")]
    public void OwnAccountSetting()
    {
        Directory.CreateDirectory(GraftPaths.OwnData);
        File.WriteAllText(UsageSharing.File, """{"lenders":{"main":["work"],"cli":["work"]}}""");
        var sharing = UsageSharing.Read();
        Assert.True(sharing.UsesOwn("main") && sharing.UsesOwn("cli"));
        Assert.Equal(["main", "work"], sharing.Choices("main"));
        SharedChats.Assign(sharing, "chat", "main", Now).WithOwn("main", false).WithOwn("main", false).Save();
        sharing = UsageSharing.Read();
        Assert.Equal("main", Assert.Single(sharing.OwnOff));
        Assert.True(sharing.UsesOwn("cli"));
        Assert.Equal(["work"], sharing.Choices("main"));
        Assert.Null(sharing.Chosen("chat", "main"));
        Assert.Equal("main", sharing.WithOwn("main", true).Chosen("chat", "main")?.To);
        SharedChats.SetLender(sharing, "main", "other", true).Save();
        Assert.False(UsageSharing.Read().UsesOwn("main"));
        UsageSharing.Read().Without("other").Without("work").Save();
        sharing = UsageSharing.Read();
        Assert.True(sharing.UsesOwn("main"));
        Assert.Equal("main", sharing.Chosen("chat", "main")?.To);
        File.WriteAllText(UsageSharing.File, """{"ownOff":null}""");
        Assert.ThrowsAny<System.Text.Json.JsonException>(() => UsageSharing.Read());
    }

    [Fact(DisplayName = "a conversation moves whole until Haiku or Sonnet is chosen to compact it")]
    public void CompactingSetting()
    {
        Directory.CreateDirectory(GraftPaths.OwnData);
        File.WriteAllText(UsageSharing.File, """{"lenders":{"main":["work"]}}""");
        Assert.Null(PoolCompaction.Model(UsageSharing.Read().CompactWith));
        (UsageSharing.Read() with { CompactWith = PoolCompaction.Haiku }).Save();
        Assert.Equal("claude-haiku-5-5", PoolCompaction.Model(UsageSharing.Read().CompactWith));
        (UsageSharing.Read() with { CompactWith = PoolCompaction.Sonnet }).Save();
        Assert.Equal("claude-sonnet-5-6", PoolCompaction.Model(UsageSharing.Read().CompactWith));
        (UsageSharing.Read() with { CompactWith = PoolCompaction.Off }).Save();
        Assert.Null(PoolCompaction.Model(UsageSharing.Read().CompactWith));
        Assert.Null(PoolCompaction.Model("a later one"));
    }

    [Fact(DisplayName = "a conversation's length is its text, and a summary asked of another model keeps every character of it")]
    public void CompactingRequest()
    {
        static byte[] B(string text) => System.Text.Encoding.UTF8.GetBytes(text);
        var picture = $$$"""{"messages":[{"content":[{"source":{"data":"{{{new string('A', 4000)}}}"}},{"type":"text","text":"{{{new string('é', 400)}}}"},{"signature":"{{{new string('B', 4000)}}}"}]}],"system":"{{{new string('C', 4000)}}}"}""";
        Assert.InRange(PoolCompaction.Length(B(picture)), 100, 120);
        Assert.Equal(0, PoolCompaction.Length(B("[1]")));
        Assert.Equal(100, PoolCompaction.Length(B($$$"""{"messages":[{"content":"{{{string.Concat(Enumerable.Repeat("\\n\\u00e9", 200))}}}"}]}""")));
        Assert.True(PoolCompaction.Length(B("""{"messages":[{"content":"\ud83d and more"}]}""")) > 0);
        Assert.Null(PoolCompaction.SummaryRequest(B("no"), "m"));
        var asked = System.Text.Json.JsonDocument.Parse(PoolCompaction.SummaryRequest(B("""{"model":"a","max_tokens":5,"messages":[{"content":"a/b \u00e9 😀"}]}"""), "m")!).RootElement;
        Assert.Equal("m", asked.GetProperty("model").GetString());
        Assert.Equal(5, asked.GetProperty("max_tokens").GetInt32());
        Assert.Equal("a/b é 😀", asked.GetProperty("messages")[0].GetProperty("content").GetString());
        Assert.False(asked.TryGetProperty("output_config", out _));
    }

    [Fact(DisplayName = "automatic compaction switched off is seen in settings saved with a byte order mark")]
    public void CompactingSwitchedOff()
    {
        Directory.CreateDirectory(GraftPaths.OwnData);
        var settings = Path.Combine(GraftPaths.OwnData, "claude-settings.json");
        PoolCompaction.SettingsFileOverride = settings;
        try
        {
            File.WriteAllText(settings, """{"autoCompactEnabled":false}""", new System.Text.UTF8Encoding(encoderShouldEmitUTF8Identifier: true));
            Assert.False(PoolCompaction.IsOn());
        }
        finally { PoolCompaction.SettingsFileOverride = null; }
    }

    [Fact(DisplayName = "a deleted Claude leaves every list that named it, as a borrower and as a lender")]
    public void DeletedClaude()
    {
        var sharing = new UsageSharing
        {
            Order = ["gone", "main"], Lenders = new() { ["main"] = ["gone", "work"], ["gone"] = ["main"], ["cli"] = ["gone"] },
            Assignments = new() { ["a"] = new("gone", Now), ["b"] = new("work", Now) }, OwnOff = ["main", "gone", "cli"],
        };
        sharing.Without("gone").Save();
        var saved = UsageSharing.Read();
        Assert.Equal("main", Assert.Single(saved.Order));
        Assert.Equal(["work"], Assert.Single(saved.Lenders).Value);
        Assert.Equal("b", Assert.Single(saved.Assignments).Key);
        Assert.Equal("main", Assert.Single(saved.OwnOff));
    }

    private static PoolLimits Reading(int week, int? five = 25) =>
        PoolLimits.FromPercent(five, Now.AddHours(1), week, Now.AddDays(1), Now);

    [Fact(DisplayName = "a weekly target defers the sender or a lender, preserving the order on each side of the target")]
    public void PreferThoseWithRoom()
    {
        var home = new PoolPolicy.Account("home", Reading(90), true, 90);
        var one = new PoolPolicy.Account("one", Reading(60), true, 55);
        var two = new PoolPolicy.Account("two", Reading(95), true);
        var three = new PoolPolicy.Account("three", Reading(94), true, 95);
        var prefer = new[] { "one", "three", "home", "two" };
        Assert.Equal(["three", "two", "one", "home"], PoolPolicy.Order("home", [home, one, two, three], prefer, Now));
        Assert.Equal(["one", "home"], PoolPolicy.Order("home", [home, one], prefer, Now));
        Assert.Equal(["home"], PoolPolicy.Order("home", [home, one with { Usable = false }], prefer, Now));
        Assert.Equal(["home", "two"], PoolPolicy.Order("home", [home, two], prefer, Now.AddDays(1)));
        Assert.Equal(["home", "two"], PoolPolicy.Order("home", [home with { WeeklyTarget = 99 }, two], prefer, Now));
        Assert.False((home with { Limits = null }).AtTarget(Now));
    }

    [Fact(DisplayName = "the relay switches at the target without rejecting the sender, pinning unseen reasoning or moving pinned requests")]
    public void ThroughTheRelay()
    {
        var state = new PoolState();
        var home = new PoolMember { Id = "home", BorrowsFrom = ["loan"], Limits = Reading(89), WeeklyTarget = 90 };
        var loan = new PoolMember { Id = "loan", Token = "fixture", Limits = Reading(10) };
        var config = new PoolConfiguration { Enabled = true, Order = ["home", "loan"], Members = [home, loan] };
        state.Configure(config, Now);
        Assert.Equal("home", state.Plan("home", "chat", false, at: Now)[0].Member);
        state.Served("home", "home", "chat", 200, [], null, PoolPolicy.ShortCache, at: Now);
        state.Observe("home", [("anthropic-ratelimit-unified-7d-utilization", "0.90")], Now);
        Assert.Equal("loan", state.Plan("home", "chat", false, at: Now)[0].Member);
        Assert.Equal("home", state.Plan("home", "unknown", false, bound: true, at: Now)[0].Member);
        Assert.Equal("home", Assert.Single(state.Plan("home", "chat", true, at: Now)).Member);
        state.Apply(new PoolPolicy.Outcome.ModelExhausted(Now.AddHours(1)), "loan", Now, "opus");
        Assert.Equal("home", Assert.Single(state.Plan("home", "chat", false, at: Now, family: "opus")).Member);
        Assert.Equal("loan", state.Plan("home", "chat", false, at: Now, family: "sonnet")[0].Member);
        state.Apply(new PoolPolicy.Outcome.Exhausted(Now.AddMinutes(1)), "loan", Now);
        var fallback = Assert.Single(state.Plan("home", "chat", false, at: Now));
        Assert.Equal("home", fallback.Member);
        Assert.False(fallback.LastResort);
        Assert.Equal("loan", state.Plan("home", "chat", false, at: Now.AddMinutes(1))[0].Member);
        state.Apply(new PoolPolicy.Outcome.LoginRefused(), "loan", Now.AddMinutes(1));
        Assert.Equal("home", Assert.Single(state.Plan("home", "chat", false, at: Now.AddMinutes(2))).Member);
    }

    [Fact(DisplayName = "a refusal without figures and partial headers cannot erase the weekly target or the other window")]
    public void PartialHeaders()
    {
        const string prefix = "anthropic-ratelimit-unified-";
        var state = new PoolState();
        var home = new PoolMember { Id = "home", BorrowsFrom = ["loan"], Limits = Reading(90), WeeklyTarget = 90 };
        var loan = new PoolMember { Id = "loan", Token = "fixture" };
        state.Configure(new() { Enabled = true, Order = ["home"], Members = [home, loan] }, Now);
        PoolLimits Limits() => state.Status("test", 1, Now, Now).Members.Single(m => m.Id == "home").Limits!;
        state.Observe("home", [(prefix + "status", "rejected"), (prefix + "representative-claim", "seven_day_opus")], Now.AddSeconds(1));
        Assert.Equal(Now, Limits().Observed);
        Assert.Equal(.9, Limits().Week);
        state.Observe("home", [(prefix + "5h-utilization", "0.28")], Now.AddSeconds(2));
        Assert.Equal(Now.AddDays(1), Limits().WeekReset);
        Assert.Equal("loan", state.Plan("home", "new", false, at: Now.AddSeconds(2))[0].Member);
        state.Observe("home", [(prefix + "7d-utilization", "0.92")], Now.AddSeconds(3));
        Assert.Equal(.28, Limits().FiveHour);
        Assert.Equal(Now.AddHours(1), Limits().FiveHourReset);
        Assert.Equal(Now.AddDays(1), Limits().WeekReset);
        var history = new SharingHistory();
        state.Observe("loan", [(prefix + "5h-utilization", "0.71")], Now);
        history.Remember([loan], state.Status("test", 1, Now, Now).Members);
        Assert.Null(history.Get(loan.AccountKey).Figures);
    }

    [Fact(DisplayName = "falling back over a weekly target never restores a lender at its five-hour, weekly or model limit")]
    public void HardLimitsStillApply()
    {
        var home = new PoolPolicy.Account("home", Reading(70), true, 65);
        var model = Reading(10) with { Models = new Dictionary<string, PoolLimits.Window> { ["fable"] = new(.99, Now.AddDays(2)) } };
        PoolPolicy.Account[] accounts = [home, new("five", Reading(65, 98), true, 55),
            new("week", Reading(99), true, 80), new("model", model, true, 55)];
        Assert.Equal(["home"], PoolPolicy.Order("home", accounts, null, Now, "fable"));
        Assert.Equal(["model", "home"], PoolPolicy.Order("home", accounts, null, Now, "opus"));
    }

    [Fact(DisplayName = "last answer and readings survive a restart independently, without the login or stale windows")]
    public void RestoredFigures()
    {
        var member = new PoolMember { Id = "loan", Name = "private name", Token = "private token",
            Account = "user", Organization = "team", Limits = Reading(75, 98) };
        var history = new SharingHistory();
        history.Remember([member], [new() { Id = member.Id, LastServed = Now }]);
        var later = Now.AddMinutes(1);
        history.Remember([member], [new() { Id = member.Id, LastServed = later,
            Limits = new PoolLimits { Observed = later, RefusedUntil = later.AddMinutes(1) } }]);
        var newer = Reading(80, 98) with { Observed = later };
        history.Remember([member], [new() { Id = member.Id, LastServed = Now, Limits = newer }]);
        var disk = File.ReadAllText(SharingHistory.FilePath);
        Assert.DoesNotContain("private", disk);
        var restored = new SharingHistory().Get(member.AccountKey);
        Assert.Equal(later, restored.LastUsed);
        Assert.Equal(98, restored.Current(later)!.FiveHour);
        Assert.Equal(0, restored.Current(Now.AddHours(1))!.FiveHour);
        Assert.Equal(80, restored.Current(Now.AddHours(1))!.Week);
        Assert.Equal(0, restored.Current(Now.AddDays(1))!.Week);
        Assert.Null(restored.Current(Now.AddDays(8)));
        var limits = restored.CurrentLimits(later)!;
        Assert.Equal((.98, .8, later), (limits.FiveHour, limits.Week, limits.Observed));
        Assert.Null(restored.CurrentLimits(Now.AddDays(8)));
        Assert.Null(restored.Latest(AnsweringAccount.FromLimits(Reading(81, null) with { Observed = Now.AddHours(1) }))
            .Current(Now.AddHours(2))!.FiveHour);
        Assert.Null(new SharingHistory().Get("user/other").LastUsed);
    }

    [Fact(DisplayName = "changing logins in the same profile does not transfer its last answer")]
    public void AccountChanged()
    {
        var state = new PoolState();
        var member = new PoolMember { Id = "main", Account = "one" };
        state.Configure(new() { Enabled = true, Members = [member] }, Now);
        state.Served("main", "main", null, 200, [], null, PoolPolicy.ShortCache, at: Now);
        state.Configure(new() { Enabled = true, Members = [member with { Account = "two" }] }, Now);
        var status = Assert.Single(state.Status("test", 1, Now, Now).Members);
        Assert.Null(status.LastServed);
        Assert.Equal(0, status.Served);
    }

    [Fact(DisplayName = "last used is local to this PC, based on calendar days rather than hours elapsed")]
    public void LocalDates()
    {
        var now = new DateTimeOffset(new DateTime(2026, 12, 4, 0, 15, 0, DateTimeKind.Local));
        Assert.StartsWith("Last used today,", new AccountActivity(LastUsed: now).LastUsedText(now));
        Assert.StartsWith("Last used yesterday,", new AccountActivity(LastUsed: now.AddMinutes(-20)).LastUsedText(now));
        Assert.Contains("2025", new AccountActivity(LastUsed: now.AddYears(-1)).LastUsedText(now));
        Assert.Equal("Last used: not seen by Graft yet", new AccountActivity().LastUsedText(now));
    }
}
