using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

[Collection("GlobalState")]
public sealed class ShortcutStoreTests : IDisposable
{
    private readonly TempDir _t = new();

    public ShortcutStoreTests() => GraftPaths.ProfilesRootOverride = _t.Dir("root");

    public void Dispose()
    {
        GraftPaths.ProfilesRootOverride = null;
        _t.Dispose();
    }

    [Theory]
    [InlineData("Work Account", "Claude-Work-Account")]
    [InlineData("Claude 2", "Claude-2")]
    [InlineData("Claude", "Claude-Profile")]
    [InlineData("!!!", "Claude-Profile")]
    public void DerivesFolderFromName(string name, string expected) =>
        Assert.Equal(expected, Shortcut.FolderName(name));

    [Theory(DisplayName = "a shortcut cannot be saved under a path or reserved Windows name")]
    [InlineData(@"..\Other")]
    [InlineData(@"C:\Other")]
    [InlineData("sub/name")]
    [InlineData("NUL.txt")]
    [InlineData("Claude.")]
    [InlineData("cLaUdE")]
    [InlineData("Claude Graft")]
    public void InvalidLinkName(string name)
    {
        var store = new ShortcutStore();
        Assert.NotNull(store.Conflict(Shortcut.New(name, folder: "Claude-Work"), null));
    }

    [Fact(DisplayName = "a shortcut passes a folder with spaces as one argument and recognises only its own links")]
    public void LinkFolder()
    {
        var shortcut = Shortcut.New("Design", folder: "Work Account");
        Assert.Equal("\"Work Account\"", shortcut.LinkArguments());
        Assert.True(shortcut.MatchesLink(shortcut.LinkArguments()));
        Assert.True(shortcut.MatchesLink("work account"));
        Assert.False(shortcut.MatchesLink("Work"));
        Assert.False(shortcut.MatchesLink("\"Work Account 2\""));
        Assert.NotNull(Graft.ValidateFolder(ChimeHook.Flag));
        Assert.NotNull(Graft.ValidateFolder("--stop-sharing"));
    }

    [Theory(DisplayName = "quoted and legacy commands keep every space in the profile folder")]
    [InlineData("Work Account")]
    [InlineData("Work  Account")]
    [InlineData("Work   Team  Account")]
    public void LinkSpacing(string folder)
    {
        var shortcut = Shortcut.New("Design", folder);
        var legacy = folder.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        foreach (var exe in new[] { "GraftLaunch.exe", "\"C:\\Program Files\\GraftLaunch.exe\"" })
        {
            var quoted = $"{exe} {shortcut.LinkArguments()}";
            var unquoted = $"{exe} {folder}";
            Assert.Equal(folder, Shortcut.LinkFolder([folder], quoted));
            Assert.Equal(folder, Shortcut.LinkFolder(legacy, unquoted));
            if (!OperatingSystem.IsWindows()) continue;
            Assert.Equal(folder, Shortcut.LinkFolder(WindowsCommandLine.Parse(quoted)[1..], quoted));
            Assert.Equal(folder, Shortcut.LinkFolder(WindowsCommandLine.Parse(unquoted)[1..], unquoted));
        }
        Assert.Null(Shortcut.LinkFolder(legacy, "GraftLaunch.exe Different Account"));
    }

    [Fact(DisplayName = "the desktop name is checked before a folder move or a change to the list")]
    public void CheckBeforeMove()
    {
        var page = File.ReadAllText(Path.Combine(Path.GetDirectoryName(Here())!, "..", "ClaudeGraft", "MainPage.xaml.cs"));
        var check = page.IndexOf("Installer.CheckInstall(shortcut, previousLink)", StringComparison.Ordinal);
        Assert.True(check >= 0 && check < page.IndexOf("Graft.MoveProfileFolder(", StringComparison.Ordinal));
        Assert.True(check < page.IndexOf("App.Store.Add(shortcut)", StringComparison.Ordinal));
    }

    [Fact(DisplayName = "the store round-trips through its json file")]
    public void RoundTrips()
    {
        var store = new ShortcutStore();
        store.Add(Shortcut.New("Work", source: ShortcutSource.Own));

        var reloaded = new ShortcutStore();
        Assert.Single(reloaded.Shortcuts);
        Assert.Equal("Work", reloaded.Shortcuts[0].Name);
        Assert.Equal(SourceKind.Own, reloaded.Shortcuts[0].Source.Kind);
    }

    [Fact(DisplayName = "an old chat prompt, editor and installation cannot undo an Auto-start opt-out")]
    public void IndependentEdits()
    {
        var store = new ShortcutStore();
        var row = Shortcut.New("Work", source: ShortcutSource.Own);
        row.KeepWarm = true;
        store.Add(row);
        var draft = row.Copy();
        draft.Name = "Studio";
        store.SetKeepWarm(row.Id, false);
        Assert.True(row.KeepWarm);
        store.StopAskingChats(row.Id, "account");
        Assert.False(new ShortcutStore().Get(row.Id)!.KeepWarm);
        store.UpdateProfile(draft);
        store.RecordInstallation(draft);
        var saved = new ShortcutStore().Get(row.Id)!;
        Assert.False(saved.KeepWarm);
        Assert.Equal("account", saved.StopAskingChatsFor);
        Assert.Equal("Studio", saved.InstalledName);

        store.Delete(row.Id);
        Assert.Throws<UnreadableStateException>(() => store.SetKeepWarm(row.Id, true));
        Assert.Throws<UnreadableStateException>(() => store.StopAskingChats(row.Id, "other"));
        Assert.Empty(new ShortcutStore().Shortcuts);
    }

    [Fact(DisplayName = "an unrecorded desktop installation can still be saved without editing the profile")]
    public void RetryInstallationRecord()
    {
        if (!OperatingSystem.IsWindows()) return;
        var store = new ShortcutStore();
        var work = Shortcut.New("Work");
        store.Add(work);
        var file = Path.Combine(GraftPaths.OwnData, "shortcuts.json");
        using (File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read))
            Assert.True(Record.Exception(() => store.RecordInstallation(work)) is IOException or UnauthorizedAccessException);

        store.Load();
        var retry = store.Get(work.Id)!;
        Assert.True(retry.InstallationPending);
        store.RecordInstallation(retry);
        var installed = new ShortcutStore().Get(work.Id)!;
        Assert.False(installed.InstallationPending);
        installed.InstalledFolder = null; // An older installation recorded only the name.
        Assert.False(installed.InstallationPending);
        installed.Name = "Studio";
        Assert.True(installed.InstallationPending);
    }

    [Fact(DisplayName = "a source that would loop back is not offered")]
    public void NoSourceLoops()
    {
        var store = new ShortcutStore();
        var a = Shortcut.New("A", source: ShortcutSource.Main);
        var b = Shortcut.New("B", source: ShortcutSource.Of(a.Id));  // B reads from A
        store.Add(a);
        store.Add(b);

        // A may not read from B — that would be A -> B -> A.
        var sourcesForA = store.AvailableSources(a);
        Assert.DoesNotContain(sourcesForA, s => s.Kind == SourceKind.Shortcut && s.ShortcutId == b.Id);
        // own and main are always on offer.
        Assert.Contains(sourcesForA, s => s.Kind == SourceKind.Own);
        Assert.Contains(sourcesForA, s => s.Kind == SourceKind.Main);
    }

    [Fact(DisplayName = "deleting a source repoints the profiles that borrowed from it back to their own chats")]
    public void DeleteRepointsChildren()
    {
        var store = new ShortcutStore();
        var source = Shortcut.New("Source", source: ShortcutSource.Own);
        var borrower = Shortcut.New("Borrower", source: ShortcutSource.Of(source.Id));
        store.Add(source);
        store.Add(borrower);

        store.Delete(source.Id);

        Assert.Null(store.Get(source.Id));
        Assert.Equal(SourceKind.Own, store.Get(borrower.Id)!.Source.Kind);
    }

    [Fact(DisplayName = "the folder is kept when another shortcut still points at it")]
    public void KeepsSharedFolder()
    {
        var store = new ShortcutStore();
        var one = Shortcut.New("One", folder: "Claude-Shared", source: ShortcutSource.Own);
        var two = Shortcut.New("Two", folder: "claude-shared", source: ShortcutSource.Own);
        store.Add(one);
        store.Add(two);
        Directory.CreateDirectory(one.ProfileDir);

        var problem = store.Delete(one.Id, deletingProfile: true);
        Assert.NotNull(problem);   // refused: two still uses the folder
        Assert.True(Directory.Exists(one.ProfileDir));
        Assert.Null(store.Get(one.Id));
        Assert.NotNull(new ShortcutStore().Get(two.Id));
    }

    [Fact(DisplayName = "a refused profile deletion keeps its shortcut and its borrowers")]
    public void FailedDeleteKeepsShortcut()
    {
        var store = new ShortcutStore();
        var invalid = Shortcut.New("Old shortcut", folder: "claudegraft");
        var borrower = Shortcut.New("Borrower", source: ShortcutSource.Of(invalid.Id));
        store.Add(invalid);
        store.Add(borrower);
        var path = Path.Combine(GraftPaths.OwnData, "shortcuts.json");
        var bytes = File.ReadAllBytes(path);
        Assert.Throws<ProfileException>(() => store.Delete(invalid.Id, deletingProfile: true));
        Assert.Equal(bytes, File.ReadAllBytes(path));
        Assert.Empty(Directory.GetFiles(GraftPaths.OwnData, "*.bak"));
        Assert.Equal(invalid.Id, store.Get(borrower.Id)!.Source.ShortcutId);
        var reloaded = new ShortcutStore();
        Assert.NotNull(reloaded.Get(invalid.Id));
        Assert.Equal(invalid.Id, reloaded.Get(borrower.Id)!.Source.ShortcutId);
    }

    [Fact(DisplayName = "a locked list keeps the profile, its borrowers and the last saved choices until a retry succeeds")]
    public void LockedList()
    {
        if (!OperatingSystem.IsWindows()) return;
        var store = new ShortcutStore();
        var source = Shortcut.New("Source", source: ShortcutSource.Own);
        var borrower = Shortcut.New("Borrower", source: ShortcutSource.Of(source.Id));
        var edited = source.Copy();
        edited.KeepWarm = true;
        store.Add(source);
        store.Add(borrower);
        Directory.CreateDirectory(source.ProfileDir);
        var marker = Path.Combine(source.ProfileDir, "keep");
        File.WriteAllText(marker, "intact");
        var path = Path.Combine(GraftPaths.OwnData, "shortcuts.json");
        var bytes = File.ReadAllBytes(path);
        using (File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            static void Refused(Action change) =>
                Assert.True(Record.Exception(change) is IOException or UnauthorizedAccessException);
            Refused(() => store.Add(Shortcut.New("Other")));
            Refused(() => store.Update(edited));
            Refused(() => store.Delete(source.Id, deletingProfile: true));
        }
        Assert.Equal(2, store.Shortcuts.Count);
        Assert.False(store.Get(source.Id)!.KeepWarm);
        Assert.Equal(source.Id, store.Get(borrower.Id)!.Source.ShortcutId);
        Assert.Equal(bytes, File.ReadAllBytes(path));
        Assert.Equal("intact", File.ReadAllText(marker));
        Assert.Empty(Directory.GetFiles(GraftPaths.OwnData, "*.bak"));
        store.Update(edited);
        Assert.True(new ShortcutStore().Get(source.Id)!.KeepWarm);
        Assert.Null(store.Delete(source.Id, deletingProfile: true));
        Assert.False(Directory.Exists(source.ProfileDir));
        Assert.Equal(SourceKind.Own, new ShortcutStore().Get(borrower.Id)!.Source.Kind);
        Assert.Empty(Directory.GetFiles(GraftPaths.OwnData, "*.bak"));
    }

    [Fact(DisplayName = "a stale confirmation cannot delete a folder that another shortcut has since adopted")]
    public void ChangedList()
    {
        var store = new ShortcutStore();
        var source = Shortcut.New("Source");
        store.Add(source);
        Directory.CreateDirectory(source.ProfileDir);
        var other = Shortcut.New("Other", source.Folder);
        new ShortcutStore().Add(other);
        Assert.Throws<UnreadableStateException>(() => store.Delete(source.Id, deletingProfile: true));
        Assert.True(Directory.Exists(source.ProfileDir));
        Assert.NotNull(new ShortcutStore().Get(other.Id));
    }

    [Fact(DisplayName = "unique names start numbering at two")]
    public void UniqueNames()
    {
        var store = new ShortcutStore();
        Assert.Equal("Claude 2", store.UniqueName());
        store.Add(Shortcut.New("Claude 2"));
        Assert.Equal("Claude 3", store.UniqueName());
    }

    [Fact(DisplayName = "a name whose folder a renamed Claude kept, or a profile still on disk holds, is not offered to a new one")]
    public void NamesPassOverFoldersInUse()
    {
        var store = new ShortcutStore();
        var renamed = Shortcut.New("Claude 2");
        store.Add(renamed);
        renamed.Name = "Work";
        store.Update(renamed);
        Assert.Equal("Claude 3", store.UniqueName());

        Directory.CreateDirectory(GraftPaths.Profile("Claude-3"));
        Assert.Equal("Claude 4", store.UniqueName());

        store.Add(Shortcut.New("claude 4", folder: "Elsewhere"));
        Assert.Equal("Claude 5", store.UniqueName());
    }

    [Fact(DisplayName = "the folder a name suggests steps past one another Claude has or one on disk, but keeps a Claude's own")]
    public void SuggestedFolders()
    {
        var store = new ShortcutStore();
        var holder = Shortcut.New("Holder", folder: "Claude-Profile");
        store.Add(holder);
        var draft = Guid.NewGuid();
        Assert.Equal("Claude-Work", store.SuggestedFolder("Work", draft));
        Assert.Equal("Claude-Profile-2", store.SuggestedFolder("", draft));
        Assert.Equal("Claude-profile-2", store.SuggestedFolder("profile", draft));
        Directory.CreateDirectory(GraftPaths.Profile("Claude-Profile-2"));
        Assert.Equal("Claude-Profile-3", store.SuggestedFolder("", draft));
        Assert.Equal("Claude-Profile", store.SuggestedFolder("", holder.Id));
    }

    [Fact(DisplayName = "a new Claude is refused a folder or a name another Claude has, while one already sharing can still be saved")]
    public void Conflicts()
    {
        var store = new ShortcutStore();
        var holder = Shortcut.New("Claude 2");
        store.Add(holder);

        var onItsFolder = Shortcut.New("Fresh", folder: "claude-2");
        Assert.Contains("“Claude 2” already uses the folder", store.Conflict(onItsFolder, null));
        Assert.Contains("already called “Claude 2”", store.Conflict(Shortcut.New("claude 2 ", folder: "Claude-Other"), null));
        Assert.Null(store.Conflict(Shortcut.New("Fresh"), null));

        var mover = Shortcut.New("Mover");
        store.Add(mover);
        var moved = mover.Copy();
        moved.Folder = "Claude-2";
        Assert.NotNull(store.Conflict(moved, mover));

        // An older version could leave two on one folder; the one there stays editable.
        var stale = Shortcut.New("Stale", folder: "Claude-2");
        store.Add(stale);
        var renamed = stale.Copy();
        renamed.Name = "Stale renamed";
        Assert.Null(store.Conflict(renamed, stale));
        renamed.Folder = "Fresh";
        Assert.NotNull(store.Conflict(renamed, stale));
    }

    [Fact(DisplayName = "two shortcuts claiming the same identity cannot replace the list on disk")]
    public void AmbiguousShortcut()
    {
        var shortcut = Shortcut.New("Work");
        Directory.CreateDirectory(GraftPaths.OwnData);
        var file = Path.Combine(GraftPaths.OwnData, "shortcuts.json");
        var text = System.Text.Json.JsonSerializer.Serialize(new[] { shortcut, shortcut });
        File.WriteAllText(file, text);
        var store = new ShortcutStore();
        Assert.NotNull(store.LoadError);
        Assert.Throws<UnreadableStateException>(() => store.Save());
        Assert.Equal(text, File.ReadAllText(file));
    }

    [Fact(DisplayName = "removing an open Claude together with its chats and login is refused before anything goes, while removing it alone is not")]
    public void OpenClaudeKeepsItsShortcut()
    {
        var store = new ShortcutStore();
        var open = Shortcut.New("Open One");
        store.Add(open);
        Assert.Contains("still open, so nothing was removed", store.DeletionRefusal(open, deletingProfile: true, isOpen: true));
        Assert.Null(store.DeletionRefusal(open, deletingProfile: false, isOpen: true));
        Assert.Null(store.DeletionRefusal(open, deletingProfile: true, isOpen: false));
        store.Add(Shortcut.New("Twin", folder: "claude-open-one"));
        Assert.Null(store.DeletionRefusal(open, deletingProfile: true, isOpen: true));

        var page = File.ReadAllText(Path.Combine(Path.GetDirectoryName(Here())!, "..", "ClaudeGraft", "MainPage.xaml.cs"));
        Assert.Contains("IsEnabled = !open", page);
        Assert.Contains("App.Store.DeletionRefusal(shortcut, deletingData,", page);
    }

    private static string Here([System.Runtime.CompilerServices.CallerFilePath] string here = "") => here;
}
