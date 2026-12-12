using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

[Collection("GlobalState")]
public sealed class ConversationContinuityTests
{
    [Fact(DisplayName = "a relay restart keeps the conversation on its account and changing organization drops the preference")]
    public void Restart()
    {
        using var temp = new TempDir();
        var previous = GraftPaths.ProfilesRootOverride;
        GraftPaths.ProfilesRootOverride = temp.Path;
        try
        {
            var sender = new PoolMember { Id = "work", Account = "owner", BorrowsFrom = ["other"] };
            var member = new PoolMember { Id = "other", Account = "a", Organization = "org", Token = "fixture" };
            var config = new PoolConfiguration { Enabled = true, Members = [sender, member], Order = ["work", "other"] };
            var relay = new PoolState();
            relay.Configure(config);
            var now = DateTimeOffset.UtcNow;
            relay.Served("other", "work", "s", 200, [], null, TimeSpan.Zero, at: now);
            ConversationHolders.Remember(new Dictionary<string, ConversationHolder>(), relay.Status("test", 1, now).Sessions, config.Members);
            var restored = new PoolState();
            config = config with { Holders = ConversationHolders.Load() };
            restored.Configure(config);
            Assert.Equal("other", restored.Plan("work", "s", false)[0].Member);
            restored.Configure(config with { Members = [sender, member with { Organization = "different" }] });
            Assert.Equal("work", restored.Plan("work", "s", false)[0].Member);
        }
        finally { GraftPaths.ProfilesRootOverride = previous; }
    }

    [Fact(DisplayName = "two organizations under the same address have separate usage and distinct names")]
    public void Organizations()
    {
        var known = new Dictionary<string, Allowance?> { ["one"] = new("A", "X"), ["two"] = new("a", "Y"), ["old"] = new("A", null) };
        Assert.Equal(new[] { "a/x", "a/y", "a" }, Allowance.Keys(known).Values);
        var one = new PoolAccount { Id = "one", Email = "tester@example.com", OrganizationName = "Team", Sealed = "" };
        var two = one with { Id = "two", OrganizationName = "Personal" };
        Assert.Equal("tester@example.com · Team", one.Title([one, two]));
    }

    [Fact(DisplayName = "the first file for an awaited transcript wakes the list in a new project")]
    public async Task FirstTranscript()
    {
        using var temp = new TempDir();
        var projects = temp.Dir("projects");
        var id = Guid.NewGuid().ToString();
        var arrived = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var watch = new TranscriptWatch(() => arrived.TrySetResult());
        watch.WaitFor(projects, [id]);
        var project = temp.Dir("projects", "first");
        await File.WriteAllTextAsync(Path.Combine(project, id + ".jsonl"), "{}\n");
        await arrived.Task.WaitAsync(TimeSpan.FromSeconds(8));
    }

    [Fact(DisplayName = "removing one saved account clears only its own settings and refuses unreadable sharing data")]
    public void RemoveAccount()
    {
        using var temp = new TempDir();
        var previous = GraftPaths.ProfilesRootOverride;
        GraftPaths.ProfilesRootOverride = temp.Path;
        try
        {
            var first = new PoolAccount { Id = "account:one", Sealed = "" };
            var second = first with { Id = "account:two" };
            PoolAccounts.Save([first, second]);
            File.WriteAllText(UsageSharing.File, """{"lenders":{"main":null}}""");
            Assert.Empty(UsageSharing.Load().Lenders);
            Assert.ThrowsAny<System.Text.Json.JsonException>(() => UsageSharing.Read());
            File.WriteAllText(UsageSharing.File, "{");
            Assert.ThrowsAny<System.Text.Json.JsonException>(() => PoolAccounts.Remove(first.Id));
            Assert.Equal(2, PoolAccounts.Load().Count);
            new UsageSharing { Order = [first.Id, second.Id], Lenders = new() { ["main"] = [first.Id, second.Id] },
                Assignments = new() { ["chat"] = new(first.Id, DateTimeOffset.UtcNow) } }.Save();
            PoolAccounts.Rename(second.Id, "Research");
            PoolAccounts.Remove(first.Id);
            Assert.Equal("Research", Assert.Single(PoolAccounts.Load()).Name);
            var sharing = UsageSharing.Load();
            Assert.Equal(second.Id, Assert.Single(sharing.Order));
            Assert.Equal(second.Id, Assert.Single(sharing.Lenders["main"]));
            Assert.Empty(sharing.Assignments);
        }
        finally { GraftPaths.ProfilesRootOverride = previous; }
    }
}
