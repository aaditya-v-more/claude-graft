using System.Text;
using System.Text.Json;
using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class SharedChatsTests
{
    private static readonly DateTimeOffset Now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);

    [Fact]
    public void SourceFiltersOnlyIncludeTheFiftyMostRecentConversationsInTheLastDay()
    {
        SharedChats.Chat Chat(string id, string sender, int minutes) => new() { Id = id, Claude = sender, LastAt = Now.AddMinutes(minutes) };
        var chats = Enumerable.Range(1, 49).Select(i => Chat(i.ToString(), "main", -i))
            .Append(Chat("cli", "cli", 0)).Append(Chat("pi", "pi", -60)).Append(Chat("old", "cli", -1500)).ToList();
        Assert.Equal(50, SharedChats.Recent(chats, SharedChats.Source.All, Now).Count);
        Assert.Equal(49, SharedChats.Recent(chats, SharedChats.Source.Desktop, Now).Count);
        Assert.Equal("cli", Assert.Single(SharedChats.Recent(chats, SharedChats.Source.Cli, Now)).Id);
        Assert.Empty(SharedChats.Recent(chats, SharedChats.Source.Pi, Now));
        Assert.Single(SharedChats.Recent(chats.Skip(1), SharedChats.Source.Pi, Now));
    }

    private static UsageSharing Sharing(Dictionary<string, string>? assignments = null) => new()
    {
        Lenders = new() { ["two"] = ["main"] },
        Assignments = (assignments ?? new()).ToDictionary(a => a.Key, a => new UsageSharing.Assignment(a.Value, Now)),
    };

    private static PoolSession S(string id, string from, string? servedBy, int minutesAgo, params PoolPass[] passed) =>
        new() { Id = id, From = from, ServedBy = servedBy, LastAt = Now.AddMinutes(-minutesAgo), PassedOver = passed };

    private static RelayStatus Status(params PoolSession[] sessions) => new() { Sessions = sessions };

    [Fact(DisplayName = "only conversations from a Claude that draws on another account are listed, the one on screen first")]
    public void Lists()
    {
        var chats = SharedChats.Build(Status(S("a", "two", "two", 1), S("b", "two", "main", 5), S("c", "main", "main", 0)),
            Sharing(), _ => null, "two", "b");
        Assert.Equal(["b", "a"], chats.Select(c => c.Id));
        Assert.Equal(["two", "main"], chats[0].Choices);
    }

    [Fact(DisplayName = "an archived conversation leaves the list, and titles come from Claude's own records")]
    public void Records()
    {
        var chats = SharedChats.Build(Status(S("a", "two", "two", 1), S("b", "two", "two", 2)), Sharing(),
            id => id == "a" ? new SharedChats.Record("Fix it", false) : new SharedChats.Record("Old", true), "two", null);
        Assert.Equal("Fix it", Assert.Single(chats).Title);
    }

    [Fact(DisplayName = "a conversation a new relay has not heard from is answered by the account chosen for it")]
    public void ChosenBeforeHeard()
    {
        var sharing = Sharing(new() { ["a"] = "main" });
        Assert.Equal("main", SharedChats.AnsweringKey(Status(), sharing, "two", "a"));
        Assert.Null(SharedChats.AnsweringKey(Status(), sharing, "two", "b"));
        Assert.Equal("two", SharedChats.AnsweringKey(Status(S("a", "two", "two", -1)), sharing, "two", "a"));
        Assert.Null(SharedChats.AnsweringKey(null, sharing, "two", "a"));
    }

    [Fact(DisplayName = "a conversation moved by hand names where it was put, until another answered for want of room")]
    public void Answering()
    {
        var moved = SharedChats.Build(Status(S("a", "two", null, 1)), Sharing(new() { ["a"] = "main" }), _ => null, "two", null)[0];
        Assert.Equal("main", SharedChats.AnsweringKey(moved));
        // Main is known to be full, so it is never asked and named in no list.
        var full = SharedChats.Build(Status(S("a", "two", "two", -1)), Sharing(new() { ["a"] = "main" }), _ => null, "two", null)[0];
        Assert.True(full.PassedOver);
        Assert.Equal("two", SharedChats.AnsweringKey(full));
        var before = SharedChats.Build(Status(S("a", "two", "two", 1)), Sharing(new() { ["a"] = "main" }), _ => null, "two", null)[0];
        Assert.False(before.PassedOver);
    }

    [Fact(DisplayName = "with a Claude's own account off its conversations go only to the others, and one given to it goes by the order")]
    public void OwnAccountOff()
    {
        var sharing = Sharing(new() { ["a"] = "two" }).WithOwn("two", false);
        var chat = Assert.Single(SharedChats.Build(Status(S("a", "two", "main", 1)), sharing, _ => null, "two", null));
        Assert.Equal(["main"], chat.Choices);
        Assert.Null(chat.Assigned);
        Assert.Equal("main", SharedChats.AnsweringKey(chat));
        Assert.Null(SharedChats.AnsweringKey(Status(), sharing, "two", "a"));
        Assert.Equal("two", SharedChats.AnsweringKey(Status(), sharing.WithOwn("two", true), "two", "a"));
    }

    [Fact(DisplayName = "manual choices survive a restart and quiet days until changed or cleared; older transient choices still expire")]
    public void Assigning()
    {
        var sharing = SharedChats.Assign(Sharing(new() { ["old"] = "two" }), "a", "main", Now);
        sharing = JsonSerializer.Deserialize<UsageSharing>(JsonSerializer.Serialize(sharing))!;
        Assert.Equal("main", sharing.Assignments["a"].To);
        var later = SharedChats.Assign(sharing, "b", "two", Now.AddDays(2));
        Assert.False(later.Assignments.ContainsKey("old"));
        Assert.Equal("main", later.Assignments["a"].To);
        later = SharedChats.Assign(later, "a", "two", Now.AddDays(3));
        Assert.Equal("two", later.Assignments["a"].To);
        Assert.False(SharedChats.Assign(later, "a", null, Now.AddDays(3)).Assignments.ContainsKey("a"));
    }

    [Fact(DisplayName = "a Claude is never its own lender, and an empty list leaves no entry behind")]
    public void Lenders()
    {
        var s = SharedChats.SetLender(new UsageSharing(), "two", "two", true);
        Assert.Empty(s.Lenders);
        s = SharedChats.SetLender(s, "two", "main", true);
        Assert.Equal(["main"], s.Lenders["two"]);
        Assert.Empty(SharedChats.SetLender(s, "two", "main", false).Lenders);
    }

    [Fact(DisplayName = "a card names what it draws on, and says first whatever is wrong")]
    public void Wording()
    {
        Assert.Equal("Shared usage: off", SharingText.Label([], k => k));
        Assert.Equal("Draws on Claude", SharingText.Label(["main"], _ => "Claude"));
        Assert.Equal(("The relay could not be started.", true), SharingText.Note(["main"], new ClaudeCodeEnvironment.State.Waiting(), "The relay could not be started."));
        Assert.Equal(("Starts the next time this Claude opens.", false), SharingText.Note(["main"], new ClaudeCodeEnvironment.State.Waiting(), null));
        Assert.Equal(("Not shared: this Claude already sets HTTPS_PROXY", true), SharingText.Note(["main"], new ClaudeCodeEnvironment.State.Conflict("HTTPS_PROXY", false), null));
        Assert.Null(SharingText.Note([], new ClaudeCodeEnvironment.State.On(), null));
        Assert.Equal((SharingText.Nobody, true), SharingText.Note(["main"], new ClaudeCodeEnvironment.State.On(), null, nobody: true));
        Assert.Equal(("The relay could not be started.", true), SharingText.Note(["main"], null, "The relay could not be started.", nobody: true));
    }

    [Fact(DisplayName = "a lender says when it is full, when its login lapsed, and when it is the same account")]
    public void Conditions()
    {
        var result = new SharedUsage.Result(
            new RelayStatus { Members = [new PoolMemberStatus { Id = "main", Limits = new PoolLimits { Week = 1, WeekReset = Now.AddDays(1), Observed = Now } }] },
            new Dictionary<string, ClaudeCodeEnvironment.State>(),
            new Dictionary<string, SharedUsage.Lending> { ["main"] = SharedUsage.Lending.Ready, ["x"] = SharedUsage.Lending.Expired }, null);
        Assert.Equal(L10n.Format("full until {0:t}", Now.AddDays(1).ToLocalTime()), SharingText.Condition("main", result, false, Now));
        Assert.StartsWith("login expired", SharingText.Condition("x", result, false, Now));
        Assert.StartsWith("same account", SharingText.Condition("main", result, true, Now));
    }

    [Fact(DisplayName = "the tray says when another account answers the conversation on screen")]
    public void Tooltip() =>
        Assert.Equal("Claude 2\nFix it · answered by Claude", FrontLabel.Tooltip("Claude 2", null, "Fix it", "Claude"));

    [Fact(DisplayName = "a record's Claude Code session is read off it, which is how the relay knows it")]
    public void CliSession() =>
        Assert.Equal("cli-1", ChatFocus.Parse(Encoding.UTF8.GetBytes("""{"sessionId":"local_1","cliSessionId":"cli-1"}"""), DateTime.UtcNow)!.Cli);

    private static ChatFocus.Record Rec(string title, string? cli, params string[] prior) =>
        new("local_" + title, title, null, false, DateTime.UtcNow, cli, PriorCli: prior);

    [Fact(DisplayName = "a chat cleared and carried on is listed once, by its new session")]
    public void ClearedChatListsOnce()
    {
        var records = SharedChats.ByCli([Rec("Fix it", "new", "old")]);
        var chats = SharedChats.Build(Status(S("old", "two", "two", 5), S("new", "two", "two", 1)), Sharing(),
            id => records.GetValueOrDefault(id), "two", null);
        Assert.Equal("new", Assert.Single(chats).Id);
    }

    [Fact(DisplayName = "earlier halves of a cleared chat are carried on, unless another record still holds one as current")]
    public void CarriedOnHalves()
    {
        var records = SharedChats.ByCli([Rec("Mine", "held"), Rec("Fix it", "new", "old", "held")]);
        Assert.True(records["old"].CarriedOn);
        Assert.False(records["new"].CarriedOn);
        Assert.False(records["held"].CarriedOn);
        Assert.Equal("Mine", records["held"].Title);
    }

    [Fact(DisplayName = "a record's earlier Claude Code sessions are read off it")]
    public void PriorSessions() =>
        Assert.Equal(["a", "b"], ChatFocus.Parse(Encoding.UTF8.GetBytes("""{"sessionId":"local_1","priorCliSessionIds":["a",3,"b"]}"""), DateTime.UtcNow)!.PriorCli);
}
