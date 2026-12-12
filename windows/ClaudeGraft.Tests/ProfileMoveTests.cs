using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

/// <summary>
/// Changing a profile's folder moves its contents to the new name rather than
/// leaving them behind, and carries the junctions, stashes and path-keyed state
/// along so a mirrored history is not misread as a first pass at its new home.
/// </summary>
[Collection("GlobalState")]
public sealed class ProfileMoveTests : IDisposable
{
    private readonly TempDir _t = new();

    public ProfileMoveTests()
    {
        GraftPaths.ProfilesRootOverride = _t.Dir("root");
        Graft.ResetCachesForTests();
    }

    public void Dispose()
    {
        GraftPaths.ProfilesRootOverride = null;
        _t.Dispose();
    }

    [Fact(DisplayName = "the chats and login follow the folder to its new name")]
    public void ContentsFollow()
    {
        var from = GraftPaths.Profile("work");
        Directory.CreateDirectory(Path.Combine(from, "claude-code-sessions", "acct", "org"));
        File.WriteAllText(Path.Combine(from, "config.json"), "{\"lastKnownAccountUuid\":\"acct\"}");
        File.WriteAllText(Path.Combine(from, "claude-code-sessions", "acct", "org", "local_a.json"), "{}");

        Assert.Equal(Graft.ProfileMove.Moved, Graft.MoveProfileFolder("work", "research"));

        var to = GraftPaths.Profile("research");
        Assert.False(Directory.Exists(from), "the old folder is gone");
        Assert.True(File.Exists(Path.Combine(to, "config.json")), "the login moved");
        Assert.True(File.Exists(Path.Combine(to, "claude-code-sessions", "acct", "org", "local_a.json")),
            "the chats moved");
    }

    [Fact(DisplayName = "a graft junction inside the profile survives the move, still pointing at its source")]
    public void JunctionSurvives()
    {
        var source = GraftPaths.Profile("source");
        var target = Path.Combine(source, "claude-code-sessions", "acct", "org");
        Directory.CreateDirectory(target);

        var from = GraftPaths.Profile("work");
        var link = Path.Combine(from, "claude-code-sessions", "acct", "org");
        Directory.CreateDirectory(Path.GetDirectoryName(link)!);
        Junction.Create(link, target);

        Assert.Equal(Graft.ProfileMove.Moved, Graft.MoveProfileFolder("work", "research"));

        var moved = Path.Combine(GraftPaths.Profile("research"), "claude-code-sessions", "acct", "org");
        Assert.True(Junction.IsLink(moved), "it is still a junction");
        Assert.True(Fs.SamePath(Junction.Target(moved)!, target), "and still points at the source");
    }

    [Fact(DisplayName = "a mirror baseline is rewritten so the new home is not read as a first pass")]
    public void MirrorBaselineFollows()
    {
        var from = GraftPaths.Profile("work");
        var source = GraftPaths.Profile("source");
        Directory.CreateDirectory(from);
        Directory.CreateDirectory(source);

        var state = Graft.LoadMirrorState();
        state.Pairs[Graft.PairKey(from, source)] = new() { ["local_a.json"] = "deadbeef" };
        Graft.SaveMirrorState(state);

        Assert.Equal(Graft.ProfileMove.Moved, Graft.MoveProfileFolder("work", "research"));

        var to = GraftPaths.Profile("research");
        // The pass that follows asks this: a profile it borrows through is not new.
        Assert.NotEmpty(Graft.MirrorPairsBorrowedBy(to));
        Assert.Empty(Graft.MirrorPairsBorrowedBy(from));
    }

    [Fact(DisplayName = "moving onto a folder already in use is refused, and changes nothing")]
    public void TargetInUseRefused()
    {
        var from = GraftPaths.Profile("work");
        Directory.CreateDirectory(from);
        File.WriteAllText(Path.Combine(from, "config.json"), "{}");
        var occupied = GraftPaths.Profile("research");
        Directory.CreateDirectory(occupied);
        File.WriteAllText(Path.Combine(occupied, "someone-elses.json"), "{}");

        Assert.Equal(Graft.ProfileMove.TargetExists, Graft.MoveProfileFolder("work", "research"));
        Assert.True(File.Exists(Path.Combine(from, "config.json")), "the source is left where it was");
        Assert.True(File.Exists(Path.Combine(occupied, "someone-elses.json")), "the target is untouched");
    }

    [Theory(DisplayName = "an unreadable state file leaves the profile and both sets of paths at their old names")]
    [InlineData("mirrored-chats.json", "{broken")]
    [InlineData("session-records.json", "{broken")]
    [InlineData("session-records.json", "{\"records\":{\"one\":null}}")]
    public void UnreadableState(string name, string content)
    {
        var from = _t.Dir("root", "work");
        var source = _t.Dir("root", "source");
        File.WriteAllText(Path.Combine(from, "config.json"), "{}");
        var state = Graft.LoadMirrorState();
        state.Pairs[Graft.PairKey(from, source)] = new() { ["local_a.json"] = "digest" };
        Graft.SaveMirrorState(state);
        var pairs = Path.Combine(GraftPaths.OwnData, "mirrored-chats.json");
        var records = Path.Combine(GraftPaths.OwnData, "session-records.json");
        new SessionRecordState { Records = new() { ["one"] = from } }.Save(records);
        var broken = Path.Combine(GraftPaths.OwnData, name);
        File.WriteAllText(broken, content);
        var before = (File.ReadAllBytes(pairs), File.ReadAllBytes(records));

        var error = Assert.Throws<UnreadableStateException>(() => Graft.MoveProfileFolder("work", "research"));
        Assert.Equal(broken, error.Path);
        Assert.True(File.Exists(Path.Combine(from, "config.json")));
        Assert.False(Directory.Exists(GraftPaths.Profile("research")));
        Assert.Equal(before.Item1, File.ReadAllBytes(pairs));
        Assert.Equal(before.Item2, File.ReadAllBytes(records));
    }

    [Theory(DisplayName = "a file held against replacement leaves the old profile, shortcut and state intact")]
    [InlineData("mirrored-chats.json")]
    [InlineData("session-records.json")]
    [InlineData("shortcuts.json")]
    public void WriteRefused(string blocked)
    {
        if (!OperatingSystem.IsWindows()) return;
        var store = new ShortcutStore();
        var original = Shortcut.New("Work", "work", ShortcutSource.Own);
        original.InstalledName = original.Name;
        store.Add(original);
        var edited = original.Copy();
        edited.Name = "Research";
        edited.Folder = "research";
        var from = _t.Dir("root", original.Folder);
        File.WriteAllText(Path.Combine(from, "config.json"), "{}");
        var source = _t.Dir("root", "source");
        var state = Graft.LoadMirrorState();
        state.Pairs[Graft.PairKey(from, source)] = new() { ["local_a.json"] = "digest" };
        Graft.SaveMirrorState(state);
        new SessionRecordState { Records = new() { ["one"] = from } }
            .Save(Path.Combine(GraftPaths.OwnData, "session-records.json"));
        var files = new[] { "mirrored-chats.json", "session-records.json", "shortcuts.json" }
            .Select(name => Path.Combine(GraftPaths.OwnData, name)).ToDictionary(path => path, File.ReadAllBytes);

        using (File.Open(Path.Combine(GraftPaths.OwnData, blocked), FileMode.Open, FileAccess.Read, FileShare.Read))
            Assert.Equal(Graft.ProfileMove.Failed, Graft.MoveProfileFolder(original.Folder, edited.Folder,
                () => store.Update(edited)));

        Assert.Equal("{}", File.ReadAllText(Path.Combine(from, "config.json")));
        Assert.False(Directory.Exists(edited.ProfileDir));
        Assert.Same(original, store.Get(original.Id));
        Assert.Equal(original.Folder, new ShortcutStore().Get(original.Id)!.Folder);
        foreach (var (path, before) in files) Assert.Equal(before, File.ReadAllBytes(path));

        Assert.Equal(Graft.ProfileMove.Moved, Graft.MoveProfileFolder(original.Folder, edited.Folder,
            () => store.Update(edited)));
        Assert.Equal(edited.Folder, new ShortcutStore().Get(original.Id)!.Folder);
        Assert.True(File.Exists(Path.Combine(edited.ProfileDir, "config.json")));
        Assert.NotEmpty(Graft.MirrorPairsBorrowedBy(edited.ProfileDir));
        Assert.Equal(edited.ProfileDir, SessionRecordState.Load(Path.Combine(GraftPaths.OwnData, "session-records.json")).Records["one"]);
        Assert.Empty(Directory.GetFiles(GraftPaths.OwnData, "*.bak"));
    }

    [Fact(DisplayName = "a blocked rollback leaves both folders intact and reports that recovery is incomplete")]
    public void RecoveryBlocked()
    {
        var from = _t.Dir("root", "work");
        File.WriteAllText(Path.Combine(from, "keep"), "profile");
        var records = Path.Combine(GraftPaths.OwnData, "session-records.json");
        new SessionRecordState { Records = new() { ["one"] = from } }.Save(records);
        var result = Graft.MoveProfileFolder("work", "research", () =>
        {
            Directory.CreateDirectory(from);
            File.WriteAllText(Path.Combine(from, "keep"), "other");
            throw new IOException("write refused");
        });
        Assert.Equal(Graft.ProfileMove.RollbackFailed, result);
        Assert.Equal("other", File.ReadAllText(Path.Combine(from, "keep")));
        Assert.Equal("profile", File.ReadAllText(Path.Combine(GraftPaths.Profile("research"), "keep")));
        Assert.Equal(GraftPaths.Profile("research"), SessionRecordState.Load(records).Records["one"]);
    }

    [Fact(DisplayName = "a profile with nothing at the old name is left for the graft to create")]
    public void NothingToMove()
    {
        Assert.Equal(Graft.ProfileMove.NothingToMove, Graft.MoveProfileFolder("work", "research"));
        Assert.False(Directory.Exists(GraftPaths.Profile("research")));
    }

    [Theory(DisplayName = "a saved shortcut cannot move a protected folder into its new profile")]
    [InlineData("claude")]
    [InlineData("ClaudeGraft")]
    [InlineData(@"..\outside")]
    public void ProtectedSource(string folder)
    {
        var original = Directory.CreateDirectory(GraftPaths.Profile(folder)).FullName;
        var marker = Path.Combine(original, "keep");
        File.WriteAllText(marker, "original");
        Assert.Equal(Graft.ProfileMove.Failed, Graft.MoveProfileFolder(folder, "research"));
        Assert.Equal("original", File.ReadAllText(marker));
        Assert.False(Directory.Exists(GraftPaths.Profile("research")));
    }

    [Fact(DisplayName = "a missing profile cannot be moved onto a folder that holds another login")]
    public void MissingSourceKeepsTarget()
    {
        var occupied = _t.Dir("root", "research");
        File.WriteAllText(Path.Combine(occupied, "config.json"), "{}");
        Assert.Equal(Graft.ProfileMove.TargetExists, Graft.MoveProfileFolder("missing", "research"));
        Assert.True(File.Exists(Path.Combine(occupied, "config.json")));
    }

    [Fact(DisplayName = "a junction to another folder cannot be moved into a profile")]
    public void LinkedSource()
    {
        var outside = _t.Dir("outside");
        var linked = GraftPaths.Profile("linked");
        Junction.Create(linked, outside);
        Assert.Equal(Graft.ProfileMove.Failed, Graft.MoveProfileFolder("linked", "research"));
        Assert.True(Junction.IsLink(linked));
        Assert.False(Directory.Exists(GraftPaths.Profile("research")));
    }
}
