using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

/// <summary>
/// A graft from end to end: two profiles merged into one history and then taken
/// apart again, each getting back exactly what it owned. The C# echo of the
/// Swift suite's "Grafting", "orphaned stash" and "going back" sections.
/// </summary>
[Collection("GlobalState")]
public sealed class GraftRoundTripTests : IDisposable
{
    private readonly TempDir _t = new();

    public GraftRoundTripTests()
    {
        GraftPaths.ProfilesRootOverride = _t.Dir("root");
        Graft.ResetCachesForTests();
    }

    public void Dispose()
    {
        GraftPaths.ProfilesRootOverride = null;
        _t.Dispose();
    }

    private string MakeProfile(string name, string account, string org, params string[] chats)
    {
        var profile = Path.Combine(GraftPaths.ProfilesRoot, name);
        Directory.CreateDirectory(profile);
        File.WriteAllText(Path.Combine(profile, "config.json"),
            $"{{\"lastKnownAccountUuid\":\"{account}\"}}");
        foreach (var store in GraftPaths.ChatStoreNames)
        {
            var dir = Path.Combine(profile, store, account, org);
            Directory.CreateDirectory(dir);
            foreach (var chat in chats)
                File.WriteAllText(Path.Combine(dir, $"local_{chat}.json"), "{}");
        }
        return profile;
    }

    private static string OrgDir(string profile, string account, string org) =>
        Path.Combine(profile, "claude-code-sessions", account, org);

    private static List<string> ChatsVisible(string profile, string account, string org)
    {
        var dir = OrgDir(profile, account, org);
        if (!Directory.Exists(dir)) return new();
        return Directory.EnumerateFiles(dir)
            .Select(Path.GetFileName)
            .Where(n => n!.StartsWith("local_") && n.EndsWith(".json"))
            .Select(n => n!["local_".Length..^".json".Length])
            .OrderBy(n => n).ToList()!;
    }

    private static bool HasChat(string profile, string account, string org, string chat) =>
        File.Exists(Path.Combine(OrgDir(profile, account, org), $"local_{chat}.json"));

    [Fact(DisplayName = "a cross-account graft merges both histories into each sidebar")]
    public void MergesHistories()
    {
        var main = MakeProfile("Claude", "AAAA", "ORG-A", "shared");
        var work = MakeProfile("Claude-Work", "BBBB", "ORG-B", "mine");

        Graft.GraftInto(main, work);

        // Both sidebars now hold the union of the two.
        Assert.Equal(new[] { "mine", "shared" }, ChatsVisible(work, "BBBB", "ORG-B"));
        Assert.Equal(new[] { "mine", "shared" }, ChatsVisible(main, "AAAA", "ORG-A"));
    }

    [Fact(DisplayName = "when a lender joins the borrower's account, chats from its previous account stay there")]
    public void LenderJoinsBorrowerAccount()
    {
        var lender = MakeProfile("Claude", "FIRST", "OLD", "first");
        var borrower = MakeProfile("Claude-Work", "NEXT", "HOME", "own");
        Graft.GraftInto(lender, borrower);
        File.WriteAllText(Path.Combine(OrgDir(borrower, "NEXT", "HOME"), "local_during.json"), "{}");

        MakeProfile("Claude", "NEXT", "HOME", "second");
        MakeProfile("Claude", "NEXT", "EXTRA", "shared");
        MakeProfile("Claude-Work", "NEXT", "EXTRA", "private");
        Graft.GraftInto(lender, borrower);
        Assert.Equal(new[] { "during", "first", "own" }, ChatsVisible(lender, "FIRST", "OLD"));
        Assert.Equal(new[] { "own", "second" }, ChatsVisible(lender, "NEXT", "HOME"));
        Assert.Equal(new[] { "own", "second" }, ChatsVisible(borrower, "NEXT", "HOME"));
        Graft.Ungraft(borrower);
        Assert.Equal(new[] { "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
        Assert.Equal(new[] { "private" }, ChatsVisible(borrower, "NEXT", "EXTRA"));
    }

    [Theory(DisplayName = "a borrowed unfiled chat goes back to its source despite the local scratch alias")]
    [InlineData(false)]
    [InlineData(true)]
    public void HandBackUnfiledChat(bool pairForgotten)
    {
        var main = MakeProfile("Claude", "AAAA", "ORG-A");
        var work = MakeProfile("Claude-Work", "BBBB", "ORG-B", "mine");
        var cwd = Path.Combine(main, "scratch-workspaces", "AAAA", "ORG-A", "scratch-2026-10-03-abcdef");
        Directory.CreateDirectory(cwd);
        File.WriteAllText(Path.Combine(OrgDir(main, "AAAA", "ORG-A"), "local_unfiled.json"),
            System.Text.Json.JsonSerializer.Serialize(new { sessionId = "local_unfiled", cwd, originCwd = cwd }));

        Graft.GraftInto(main, work);
        Assert.True(HasChat(work, "BBBB", "ORG-B", "unfiled"));
        if (pairForgotten)
        {
            Graft.ForgetMirrors(work);
            Graft.GraftInto(main, work);
        }
        Graft.Ungraft(work);
        Assert.Equal(new[] { "mine" }, ChatsVisible(work, "BBBB", "ORG-B"));
        Assert.True(HasChat(main, "AAAA", "ORG-A", "unfiled"));
    }

    [Fact(DisplayName = "grafting a profile from itself changes nothing")]
    public void SelfGraftIsNoOp()
    {
        var profile = MakeProfile("Claude-Selfie", "AAAA", "ORG1", "one");
        File.WriteAllText(Path.Combine(profile, "window-state.json"), "kept");

        Graft.GraftInto(profile, profile);

        Assert.False(Junction.IsLink(Path.Combine(profile, "window-state.json")));
        Assert.Equal("kept", File.ReadAllText(Path.Combine(profile, "window-state.json")));
        Assert.True(HasChat(profile, "AAAA", "ORG1", "one"));
    }

    [Fact(DisplayName = "going back hands the profile its own chats and leaves what it merged in the source")]
    public void UngraftHandsBackOwn()
    {
        var main = MakeProfile("Claude", "AAAA", "ORG-A", "shared");
        var work = MakeProfile("Claude-Work", "BBBB", "ORG-B", "mine");
        Graft.GraftInto(main, work);

        // The profile writes a new chat while it is borrowing.
        File.WriteAllText(Path.Combine(OrgDir(work, "BBBB", "ORG-B"), "local_written_since.json"), "{}");

        Graft.Ungraft(work);

        // Its own history comes back, and the borrowed copies are gone.
        Assert.Equal(new[] { "mine" }, ChatsVisible(work, "BBBB", "ORG-B"));
        // The stash was folded back in, not abandoned beside the copies.
        Assert.False(Directory.Exists(
            Path.Combine(work, "claude-code-sessions", "BBBB", ".ORG-B.graft-own")));
        // What it wrote while borrowing went to the profile it borrowed from...
        Assert.True(HasChat(main, "AAAA", "ORG-A", "written_since"));
        // ...and the merge is one-way: what came into the source stays there.
        Assert.True(HasChat(main, "AAAA", "ORG-A", "mine"));
    }

    [Fact(DisplayName = "going back restores a stashed organization even if its live folder disappeared")]
    public void RestoresOrphanedOrganization()
    {
        var main = MakeProfile("Claude", "AAAA", "ORG-A", "shared");
        var work = MakeProfile("Claude-Work", "BBBB", "ORG-B", "mine");
        var folder = OrgDir(work, "BBBB", "ORG-B");
        var linked = Path.Combine(Path.GetDirectoryName(folder)!, ".LINK.graft-own");
        Graft.GraftInto(main, work);
        Directory.Delete(folder, recursive: true);
        Junction.Create(linked, main);
        Graft.Ungraft(work);

        Assert.Equal(new[] { "mine" }, ChatsVisible(work, "BBBB", "ORG-B"));
        Assert.False(Directory.Exists(Graft.StashPath(folder)));
        Assert.True(Junction.IsLink(linked));
    }

    [Fact(DisplayName = "undoing an old pair through a linked account folder leaves the lender's chats intact")]
    public void HandBackSkipsLinkedAccount()
    {
        var main = MakeProfile("Claude", "AAAA", "ORG", "shared");
        var work = MakeProfile("Claude-Work", "BBBB", "ORG");
        var source = OrgDir(main, "AAAA", "ORG");
        var mine = OrgDir(work, "BBBB", "ORG");
        Graft.MirrorChatFolders(mine, source);
        var borrowerAccount = Path.GetDirectoryName(mine)!;
        Directory.Delete(borrowerAccount, recursive: true);
        Junction.Create(borrowerAccount, Path.GetDirectoryName(source)!);

        Graft.UnmirrorChatStores(work);
        Assert.True(HasChat(main, "AAAA", "ORG", "shared"));
    }

    [Fact(DisplayName = "undoing a pair after the lender's organization disappears keeps the remaining copies")]
    public void HandBackSkipsMissingSource()
    {
        var main = MakeProfile("Claude", "AAAA", "ORG", "shared");
        var work = MakeProfile("Claude-Work", "BBBB", "ORG");
        var source = OrgDir(main, "AAAA", "ORG");
        Graft.MirrorChatFolders(OrgDir(work, "BBBB", "ORG"), source);
        Directory.Delete(source, recursive: true);

        Graft.UnmirrorChatStores(work);
        Assert.False(Directory.Exists(source));
        Assert.True(HasChat(work, "BBBB", "ORG", "shared"));
    }
}
