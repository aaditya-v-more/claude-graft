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

    [Fact(DisplayName = "a first pass cannot leave borrowed records behind if the pair could not be recorded")]
    public void UnrecordedFirstPass()
    {
        var lender = MakeProfile("Claude", "FIRST", "OLD", "first");
        var borrower = MakeProfile("Claude-Work", "NEXT", "HOME", "own");
        var state = Path.Combine(GraftPaths.OwnData, "mirrored-chats.json");
        Assert.True(Graft.SaveMirrorState(new MirrorState()));
        using (File.Open(state, FileMode.Open, FileAccess.Read, FileShare.Read))
            Graft.GraftInto(lender, borrower);

        Assert.Empty(Graft.MirrorPairsBorrowedBy(borrower));
        Assert.Equal(new[] { "first" }, ChatsVisible(lender, "FIRST", "OLD"));
        Assert.Equal(new[] { "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
        MakeProfile("Claude", "SECOND", "NEW", "second");
        Graft.GraftInto(lender, borrower);
        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "own", "second" }, ChatsVisible(lender, "SECOND", "NEW"));
    }

    [Theory(DisplayName = "a switch waits for the old record and the pair list before sharing with a new lender")]
    [InlineData("NEXT", true)]
    [InlineData("NEXT", false)]
    [InlineData("OTHER", true)]
    [InlineData("OTHER", false)]
    public void RetryHandover(string account, bool blockStateSave)
    {
        var lender = MakeProfile("Claude", "FIRST", "OLD", "first");
        var borrower = MakeProfile("Claude-Work", "NEXT", "HOME", "own");
        Graft.GraftInto(lender, borrower);
        var mine = OrgDir(borrower, "NEXT", "HOME");
        var old = OrgDir(lender, "FIRST", "OLD");
        MakeProfile("Claude", account, "HOME", "second");

        var path = blockStateSave ? Path.Combine(GraftPaths.OwnData, "mirrored-chats.json")
                                  : Path.Combine(old, "local_first.json");
        using (File.Open(path, FileMode.Open, FileAccess.Read, blockStateSave ? FileShare.Read : FileShare.None))
            Graft.GraftInto(lender, borrower);

        Assert.Equal(Graft.PairKey(mine, old), Assert.Single(Graft.MirrorPairsBorrowedBy(mine)));
        Assert.Equal(new[] { "first", "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
        Assert.Equal(new[] { "second" }, ChatsVisible(lender, account, "HOME"));
        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "first", "own" }, ChatsVisible(lender, "FIRST", "OLD"));

        Graft.GraftInto(lender, borrower);
        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "first", "own" }, ChatsVisible(lender, "FIRST", "OLD"));
        Assert.Equal(new[] { "own", "second" }, ChatsVisible(lender, account, "HOME"));
        Assert.Equal(new[] { "own", "second" }, ChatsVisible(borrower, "NEXT", "HOME"));
    }

    [Fact(DisplayName = "an interrupted handover refills the borrower's missing copies without deleting the originals")]
    public void InterruptedPruning()
    {
        var lender = MakeProfile("Claude", "FIRST", "OLD", "a", "b");
        var borrower = MakeProfile("Claude-Work", "NEXT", "HOME", "own");
        Graft.GraftInto(lender, borrower);
        var mine = OrgDir(borrower, "NEXT", "HOME");
        MakeProfile("Claude", "NEXT", "HOME", "second");

        using (File.Open(Path.Combine(mine, "local_b.json"), FileMode.Open, FileAccess.Read, FileShare.Read))
            Graft.GraftInto(lender, borrower);
        Assert.Equal(new[] { "b", "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
        Assert.Equal(new[] { "second" }, ChatsVisible(lender, "NEXT", "HOME"));
        Assert.Empty(Graft.LoadMirrorState().Pairs[Assert.Single(Graft.MirrorPairsBorrowedBy(mine))]);

        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "a", "b", "own" }, ChatsVisible(lender, "FIRST", "OLD"));
        Assert.Equal(new[] { "a", "b", "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
        Graft.GraftInto(lender, borrower);
        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "own", "second" }, ChatsVisible(lender, "NEXT", "HOME"));
        Assert.Equal(new[] { "a", "b", "own" }, ChatsVisible(lender, "FIRST", "OLD"));
        Assert.DoesNotContain("\"retiring\"", File.ReadAllText(Path.Combine(GraftPaths.OwnData, "mirrored-chats.json")));
        Graft.Ungraft(borrower);
        Assert.Equal(new[] { "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
    }

    [Fact(DisplayName = "a lender opening the borrower's organization later receives only the borrower's own history")]
    public void DelayedOrganization()
    {
        var lender = MakeProfile("Claude", "FIRST", "OLD", "first");
        var borrower = MakeProfile("Claude-Work", "NEXT", "HOME", "own");
        Graft.GraftInto(lender, borrower);
        File.WriteAllText(Path.Combine(OrgDir(borrower, "NEXT", "HOME"), "local_during.json"), "{}");

        MakeProfile("Claude", "NEXT", "EXTRA", "extra");
        Graft.GraftInto(lender, borrower);
        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "during", "first", "own" }, ChatsVisible(lender, "FIRST", "OLD"));
        Assert.Equal(new[] { "own" }, ChatsVisible(borrower, "NEXT", "HOME"));

        File.WriteAllText(Path.Combine(OrgDir(borrower, "NEXT", "HOME"), "local_later.json"), "{}");
        MakeProfile("Claude", "NEXT", "HOME", "second");
        Graft.GraftInto(lender, borrower);
        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "later", "own", "second" }, ChatsVisible(lender, "NEXT", "HOME"));
        Assert.Equal(new[] { "later", "own", "second" }, ChatsVisible(borrower, "NEXT", "HOME"));
        Assert.Equal(new[] { "extra" }, ChatsVisible(lender, "NEXT", "EXTRA"));
        Graft.Ungraft(borrower);
        Assert.Equal(new[] { "later", "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
    }

    [Fact(DisplayName = "an organization returning after a gap does not restore deleted chats from its ownership stash")]
    public void DelayedOrganizationKeepsDeletions()
    {
        var lender = MakeProfile("Claude", "FIRST", "OLD", "first");
        var borrower = MakeProfile("Claude-Work", "NEXT", "HOME", "own", "removed");
        Graft.GraftInto(lender, borrower);
        File.Delete(Path.Combine(OrgDir(borrower, "NEXT", "HOME"), "local_removed.json"));

        MakeProfile("Claude", "NEXT", "EXTRA", "extra");
        Graft.GraftInto(lender, borrower);
        MakeProfile("Claude", "NEXT", "HOME", "second");
        Graft.GraftInto(lender, borrower);
        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "first", "own" }, ChatsVisible(lender, "FIRST", "OLD"));
        Assert.Equal(new[] { "own", "second" }, ChatsVisible(lender, "NEXT", "HOME"));
        Assert.Equal(new[] { "own", "second" }, ChatsVisible(borrower, "NEXT", "HOME"));
    }

    [Fact(DisplayName = "switching away from a shared account waits for every old organization to be readable")]
    public void WaitsForAllOrganizations()
    {
        var lender = MakeProfile("Claude", "TEAM", "A", "first");
        MakeProfile("Claude", "TEAM", "B", "other");
        var borrower = MakeProfile("Claude-Work", "TEAM", "A", "mine");
        MakeProfile("Claude-Work", "TEAM", "B", "private");
        Graft.GraftInto(lender, borrower);
        Directory.SetLastWriteTimeUtc(OrgDir(borrower, "TEAM", "A"), DateTime.UtcNow.AddMinutes(5));
        MakeProfile("Claude", "NEXT", "HOME", "second");

        var locked = Path.Combine(OrgDir(lender, "TEAM", "B"), "local_other.json");
        using (File.Open(locked, FileMode.Open, FileAccess.Read, FileShare.None))
            Graft.GraftInto(lender, borrower);
        Assert.Equal(new[] { "second" }, ChatsVisible(lender, "NEXT", "HOME"));
        Assert.Equal(new[] { "first", "mine" }, ChatsVisible(borrower, "TEAM", "A"));
        Assert.Equal(new[] { "other", "private" }, ChatsVisible(borrower, "TEAM", "B"));

        Graft.GraftInto(lender, borrower);
        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "mine", "second" }, ChatsVisible(lender, "NEXT", "HOME"));
        Assert.Equal(new[] { "private" }, ChatsVisible(borrower, "TEAM", "B"));
        Assert.Equal(new[] { "other", "private" }, ChatsVisible(lender, "TEAM", "B"));
    }

    [Fact(DisplayName = "a lost lender's only remaining copies stay local during a switch and on return to own chats")]
    public void MissingOldSource()
    {
        var lender = MakeProfile("Claude", "FIRST", "OLD", "first");
        var borrower = MakeProfile("Claude-Work", "NEXT", "HOME", "own");
        Graft.GraftInto(lender, borrower);
        var old = OrgDir(lender, "FIRST", "OLD");
        Directory.Delete(old, recursive: true);
        MakeProfile("Claude", "NEXT", "HOME", "second");

        Graft.GraftInto(lender, borrower);
        Graft.MirrorKnownPairs();
        Assert.False(Directory.Exists(old));
        Assert.Equal(new[] { "second" }, ChatsVisible(lender, "NEXT", "HOME"));
        Graft.Ungraft(borrower);
        Assert.Equal(new[] { "first", "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
        Assert.Empty(Graft.MirrorPairsBorrowedBy(borrower));
    }

    [Fact(DisplayName = "a failed return to own chats preserves both the old pair and its ownership stash for retry")]
    public void RetryUngraft()
    {
        var lender = MakeProfile("Claude", "FIRST", "OLD", "first");
        var borrower = MakeProfile("Claude-Work", "NEXT", "HOME", "own");
        Graft.GraftInto(lender, borrower);
        var state = Path.Combine(GraftPaths.OwnData, "mirrored-chats.json");
        using (File.Open(state, FileMode.Open, FileAccess.Read, FileShare.Read))
            Graft.Ungraft(borrower);

        Assert.True(Directory.Exists(Graft.StashPath(OrgDir(borrower, "NEXT", "HOME"))));
        Assert.Equal(new[] { "first", "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
        Graft.MirrorKnownPairs();
        Assert.Equal(new[] { "first", "own" }, ChatsVisible(lender, "FIRST", "OLD"));
        Graft.Ungraft(borrower);
        Assert.Equal(new[] { "own" }, ChatsVisible(borrower, "NEXT", "HOME"));
    }

    [Theory(DisplayName = "converting and undoing a linked store or organization preserves the lender's own pairing")]
    [InlineData(true, "TEAM")]
    [InlineData(false, "TEAM")]
    [InlineData(false, "OTHER")]
    public void LinkedStoreKeepsLendersPair(bool wholeStore, string account)
    {
        var source = MakeProfile("Claude", "TEAM", "HOME", "shared");
        var lender = MakeProfile("Claude-One", "TEAM", "HOME", "one");
        var borrower = MakeProfile("Claude-Two", account, "HOME", "two");
        Graft.GraftInto(source, lender);
        var theirs = OrgDir(lender, "TEAM", "HOME");
        var upstream = Graft.PairKey(theirs, OrgDir(source, "TEAM", "HOME"));
        var link = wholeStore ? Path.Combine(borrower, "claude-code-sessions") : OrgDir(borrower, account, "HOME");
        Directory.Move(link, Graft.StashPath(link));
        Junction.Create(link, wholeStore ? Path.Combine(lender, "claude-code-sessions") : theirs);

        Graft.GraftInto(lender, borrower);
        Assert.False(Junction.IsLink(link));
        Assert.Equal(new[] { "one", "shared", "two" }, ChatsVisible(borrower, account, "HOME"));
        Graft.Ungraft(borrower);
        Graft.MirrorKnownPairs();
        Assert.Equal(upstream, Assert.Single(Graft.MirrorPairsBorrowedBy(theirs)));
        Assert.True(HasChat(lender, "TEAM", "HOME", "shared"));
        Assert.Equal(new[] { "two" }, ChatsVisible(borrower, account, "HOME"));
    }

    [Theory(DisplayName = "a pair cannot be both active and retiring or be retired twice")]
    [InlineData(true)]
    [InlineData(false)]
    public void RejectsConflictingRetirements(bool active)
    {
        var key = Graft.PairKey(_t.Dir("borrower"), _t.Dir("lender"));
        var state = new MirrorState { Retiring = active ? [key] : [key, key] };
        if (active) state.Pairs[key] = new() { ["local_first.json"] = "11" };
        var path = Path.Combine(GraftPaths.OwnData, "mirrored-chats.json");
        Assert.True(state.Save(path));
        Assert.Throws<UnreadableStateException>(() => MirrorState.Load(path));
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

    [Theory(DisplayName = "redirecting either side of an established pair never shares or removes a third profile's chats")]
    [InlineData(true, 0)][InlineData(false, 0)]
    [InlineData(true, 1)][InlineData(false, 1)]
    [InlineData(true, 2)][InlineData(false, 2)]
    [InlineData(true, 3)][InlineData(false, 3)]
    public void RedirectedPair(bool replaceBorrower, int parents)
    {
        if (!OperatingSystem.IsWindows()) return;
        var source = MakeProfile("Claude", "TEAM", "HOME", "shared");
        var borrower = MakeProfile("Claude-Work", "TEAM", "HOME", "mine");
        var third = MakeProfile("Claude-Other", "TEAM", "HOME", "private", "shared");
        Directory.Delete(Path.Combine(source, "local-agent-mode-sessions"), recursive: true);
        Graft.GraftInto(source, borrower);
        var peer = replaceBorrower ? source : borrower;
        var redirect = OrgDir(replaceBorrower ? borrower : source, "TEAM", "HOME");
        var target = OrgDir(third, "TEAM", "HOME");
        for (var i = 0; i < parents; i++)
        {
            redirect = Path.GetDirectoryName(redirect)!;
            target = Path.GetDirectoryName(target)!;
        }
        Directory.Move(redirect, Path.Combine(_t.Path, "original"));
        Junction.Create(redirect, target);
        var calls = 0;
        Graft.RunningClaudesOverride = () => [];
        SidebarSync.StorageOverride = (_, _, _) => { calls++; return new(); };
        try
        {
            Assert.Equal(0, Graft.MirrorKnownPairs());
            Graft.GraftInto(source, borrower);
            Assert.True(Junction.IsLink(redirect));
            SidebarSync.Synchronize(peer);
            Assert.Equal(0, calls);
            Assert.Single(Graft.LoadMirrorState().Pairs);
            Assert.Equal(0, Graft.UnmirrorChatStores(borrower));
            Assert.Empty(Graft.LoadMirrorState().Pairs);
            Assert.Equal(new[] { "mine", "shared" }, ChatsVisible(peer, "TEAM", "HOME"));
            Assert.Equal(new[] { "private", "shared" }, ChatsVisible(third, "TEAM", "HOME"));
        }
        finally
        {
            SidebarSync.StorageOverride = null;
            Graft.RunningClaudesOverride = null;
        }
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
