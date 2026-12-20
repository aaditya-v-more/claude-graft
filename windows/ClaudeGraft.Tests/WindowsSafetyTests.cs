using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

[Collection("GlobalState")]
public sealed class WindowsSafetyTests : IDisposable
{
    private readonly TempDir _temp = new();
    private readonly TimeSpan _patience = StateLock.Patience;
    private readonly Action<string, string?> _starter = Launcher.Starter;
    private readonly Func<IReadOnlyList<(int pid, string command)>> _enumerate = ClaudeProcesses.Enumerate;
    public WindowsSafetyTests()
    {
        GraftPaths.ProfilesRootOverride = _temp.Dir("profiles");
        GraftPaths.ClaudeProjectsOverride = _temp.Dir("transcripts");
    }
    public void Dispose()
    {
        GraftPaths.ProfilesRootOverride = null;
        GraftPaths.ClaudeProjectsOverride = null;
        StateLock.Patience = _patience;
        Launcher.Starter = _starter;
        ClaudeProcesses.Enumerate = _enumerate;
        _temp.Dispose();
    }

    [Theory(DisplayName = "Windows aliases, device names and reserved characters cannot become profile folders")]
    [InlineData("claude")][InlineData("CLAUDE")][InlineData("claudegraft")]
    [InlineData("Claude.")][InlineData("work.")]
    [InlineData("NUL")][InlineData("nul.json")][InlineData("COM1")][InlineData("LPT9.txt")]
    [InlineData("CONIN$")][InlineData("a*b")][InlineData("a?b")]
    [InlineData("a|b")][InlineData("a<b")][InlineData("a>b")][InlineData("a\"b")]
    public void InvalidNames(string value) => Assert.NotNull(Graft.ValidateFolder(value));

    [Fact(DisplayName = "a profile whose name is a prefix of another's does not contain it")]
    public void SiblingIsOutside()
    {
        var one = _temp.Dir("Claude");
        var other = _temp.Dir("Claude-Work", "store");
        Assert.False(Junction.ResolvesInside(other, one));
    }

    [Fact(DisplayName = "a real folder reached through a linked store resolves outside the profile")]
    public void LinkedAncestor()
    {
        _temp.Dir("source", "account", "org");
        var profile = _temp.Dir("profile");
        var store = Path.Combine(profile, "store");
        Junction.Create(store, _temp.Dir("source"));
        var through = Path.Combine(store, "account", "org");
        Assert.False(Junction.ResolvesInside(through, profile));
    }

    [Fact(DisplayName = "a folder not made yet under a linked store resolves outside the profile")]
    public void MissingUnderLinkedAncestor()
    {
        _temp.Dir("source", "account");
        var profile = _temp.Dir("profile");
        var store = Path.Combine(profile, "store");
        Junction.Create(store, _temp.Dir("source"));
        Assert.False(Junction.ResolvesInside(Path.Combine(store, "account", "new-org"), profile));
    }

    [Fact(DisplayName = "a junction path holding percent signs is taken literally")]
    public void LiteralJunctionPaths()
    {
        var source = _temp.Dir("source %TEMP% & data");
        File.WriteAllText(Path.Combine(source, "keep.txt"), "keep");
        var link = Path.Combine(_temp.Path, "link %TEMP% & data");
        Junction.Create(link, source);
        Assert.Equal("keep", File.ReadAllText(Path.Combine(link, "keep.txt")));
    }

    [Fact(DisplayName = "a junction whose target has gone is still a link that can be removed")]
    public void DanglingJunction()
    {
        var source = _temp.Dir("vanishing");
        var link = Path.Combine(_temp.Path, "dangling");
        Junction.Create(link, source);
        Directory.Delete(source);
        Assert.True(Junction.IsLink(link));
        Junction.Remove(link);
        Assert.False(Fs.Exists(link));
    }

    [Fact(DisplayName = "a record another process holds open never costs the other side its copy")]
    public void LockedRecord()
    {
        var one = _temp.Dir("one");
        var other = _temp.Dir("other");
        foreach (var name in new[] { "local_locked.json", "local_other.json" })
        {
            File.WriteAllText(Path.Combine(one, name), "{}");
            File.WriteAllText(Path.Combine(other, name), "{}");
        }
        Graft.MirrorChatFolders(one, other);
        using (File.Open(Path.Combine(one, "local_locked.json"), FileMode.Open, FileAccess.ReadWrite, FileShare.None))
        {
            Graft.MirrorChatFolders(one, other);
            Graft.MirrorChatFolders(one, other);
            Assert.True(File.Exists(Path.Combine(other, "local_locked.json")));
        }
    }

    [Fact(DisplayName = "a mirror state that will not parse is unreadable, never a first pass")]
    public void CorruptMirrorStateNotEmpty()
    {
        var state = Path.Combine(GraftPaths.OwnData, "mirrored-chats.json");
        Directory.CreateDirectory(GraftPaths.OwnData);
        File.WriteAllText(state, "{broken");
        Assert.ThrowsAny<Exception>(() => MirrorState.Load(state));
    }

    [Fact(DisplayName = "deleting a profile that is a junction leaves its target alone")]
    public void LinkedProfileDeletion()
    {
        var target = _temp.Dir("outside");
        File.WriteAllText(Path.Combine(target, "keep"), "keep");
        var link = GraftPaths.Profile("linked");
        Junction.Create(link, target);
        Assert.Throws<ProfileException>(() => Graft.DeleteProfile(link, _ => false));
        Assert.Equal("keep", File.ReadAllText(Path.Combine(target, "keep")));
    }

    [Fact(DisplayName = "an unreadable shortcut list is never saved over with an empty one")]
    public void CorruptShortcutState()
    {
        Directory.CreateDirectory(GraftPaths.OwnData);
        var path = Path.Combine(GraftPaths.OwnData, "shortcuts.json");
        File.WriteAllText(path, "{broken");
        var store = new ShortcutStore();
        try { store.Save(); } catch { }
        Assert.Equal("{broken", File.ReadAllText(path));
    }

    [Theory(DisplayName = "a shortcut list with an unknown chat source or a null entry stays intact")]
    [InlineData("""[{"name":"Work","folder":"Claude-Work","source":{"kind":92}}]""")]
    [InlineData("""[{"name":"Work","folder":"Claude-Work","source":null}]""")]
    [InlineData("[null]")]
    public void InvalidShortcutState(string content)
    {
        Directory.CreateDirectory(GraftPaths.OwnData);
        var path = Path.Combine(GraftPaths.OwnData, "shortcuts.json");
        File.WriteAllText(path, content);
        var store = new ShortcutStore();
        Assert.NotNull(store.LoadError);
        Assert.Empty(store.ChatStoreNeighbours(null));
        Assert.Throws<UnreadableStateException>(store.Save);
        Assert.Equal(content, File.ReadAllText(path));
    }

    [Fact(DisplayName = "a missing state file starts empty while a directory at its path refuses the pass")]
    public void MissingAndUnreadableState()
    {
        var path = Path.Combine(GraftPaths.OwnData, "mirrored-chats.json");
        Assert.Empty(MirrorState.Load(path).Pairs);
        Directory.CreateDirectory(path);
        Assert.Throws<UnreadableStateException>(() => MirrorState.Load(path));
    }

    [Fact(DisplayName = "the Claude Code copy inside a profile is not the desktop app")]
    public void StoreProcesses()
    {
        Assert.False(ClaudeProcesses.IsClaudeDesktop("\"C:\\profiles\\Claude-Work\\claude-code\\1.0\\claude.exe\""));
    }

    [Theory(DisplayName = "each way of spelling the data directory on a command line is recognised")]
    [InlineData("--user-data-dir=\"C:\\profiles\\Work account\"")]
    [InlineData("\"--user-data-dir=C:\\profiles\\Work account\"")]
    [InlineData("--user-data-dir \"C:\\profiles\\Work account\"")]
    public void ProfileArguments(string flags) =>
        Assert.True(ClaudeProcesses.CarriesDataDir("\"C:\\AnthropicClaude\\app-1.0\\claude.exe\" " + flags, @"C:\profiles\Work account"));

    [Fact(DisplayName = "a data-directory flag spelled inside another argument is not one")]
    public void MisleadingArgument() =>
        Assert.False(ClaudeProcesses.CarriesDataDir("claude.exe --other=--user-data-dir=C:\\profiles\\work", @"C:\profiles\work"));

    [Theory(DisplayName = "an unreadable session state is not an empty one")]
    [InlineData("{broken")][InlineData("null")]
    public void UnreadableSessionState(string content)
    {
        var path = _temp.Write("session-state.json", content);
        Assert.ThrowsAny<Exception>(() => SessionRecordState.Load(path));
    }

    [Fact(DisplayName = "a scoped Fable limit is read apart from the weekly one")]
    public void FableLimit()
    {
        using var json = System.Text.Json.JsonDocument.Parse("""
        {"five_hour":{"utilization":12},"seven_day":{"utilization":34},
         "limits":[{"kind":"weekly_scoped","scope":{"model":{"display_name":"Fable"}},"percent":56,"resets_at":"2026-10-01T00:00:00Z"}]}
        """);
        Assert.Equal(56, UsageApi.ReadingFrom(json.RootElement)!.Fable);
    }

    [Theory(DisplayName = "a record that will not read does not withdraw its session on repeated sweeps")]
    [InlineData("{broken")][InlineData("{}")][InlineData("{\"cliSessionId\":42}")][InlineData("{\"cliSessionId\":\" \"}")]
    public void UnreadableRecordDoesNotWithdraw(string content)
    {
        var profile = GraftPaths.Profile("Work");
        var org = Path.Combine(profile, "claude-code-sessions", "account", "org");
        Directory.CreateDirectory(org);
        File.WriteAllText(Path.Combine(org, "local_record.json"), content);
        var stateFile = Path.Combine(GraftPaths.OwnData, "session-records.json");
        new SessionRecordState { Records = new() { ["remembered"] = Fs.Resolve(org) } }.Save(stateFile);
        Graft.FileMissingSessionRecords(new[] { profile }, () => false);
        Graft.FileMissingSessionRecords(new[] { profile }, () => false);
        var state = SessionRecordState.Load(stateFile);
        Assert.Empty(state.Withdrawn);
        Assert.Contains("remembered", state.Records.Keys);
    }

    private static void Transcript(string session, string title)
    {
        var project = Directory.CreateDirectory(Path.Combine(GraftPaths.ClaudeProjects, "project"));
        File.WriteAllText(Path.Combine(project.FullName, session + ".jsonl"), $$"""
            {"type":"bridge-session","sessionId":"{{session}}","bridgeSessionId":"cse_01","ownerAccountUuid":"account","ownerOrganizationUuid":"org"}
            {"type":"user","promptId":"p1","cwd":"C:\\w","message":{"role":"user"},"timestamp":"2026-08-29T17:00:00.000Z"}
            {"type":"assistant","cwd":"C:\\w","message":{"model":"claude-opus-5"},"timestamp":"2026-08-29T17:00:10.000Z"}
            {"type":"custom-title","customTitle":"{{title}}"}
            """);
    }

    [Theory(DisplayName = "a store seen twice still refreshes a readable chat beside a torn one without inferring deletions")]
    [InlineData(true)][InlineData(false)]
    public void PartialStoreWithAlias(bool linkedParent)
    {
        if (!OperatingSystem.IsWindows()) return;
        Graft.ResetCachesForTests();
        var profile = Profile("Claude", "account", "org");
        var org = Path.Combine(profile, "claude-code-sessions", "account", "org");
        Transcript("visible", "Before");
        Assert.Single(Graft.FileMissingSessionRecords([profile], () => false));
        var alias = Profile("Alias", "account", "org");
        var link = Path.Combine(alias, "claude-code-sessions", "account", "org");
        if (linkedParent) link = Path.GetDirectoryName(link)!;
        Directory.Delete(link, recursive: true);
        Junction.Create(link, linkedParent ? Path.GetDirectoryName(org)! : org);
        var torn = Path.Combine(org, "local_original.json");
        const string repaired = """{"cliSessionId":"hidden"}""";
        File.WriteAllText(torn, new string('{', repaired.Length));
        var stamp = File.GetLastWriteTimeUtc(torn);
        Transcript("visible", "A longer updated title");
        Transcript("hidden", "Do not refile");
        var contents = Graft.SessionStoreContents();
        Assert.Equal(WindowsPaths.Resolve(org), contents.Records["visible"]);
        Assert.Empty(contents.Stores);
        Assert.Empty(Graft.FileMissingSessionRecords([profile], () => false));
        Assert.Contains("A longer updated title", File.ReadAllText(Path.Combine(org, "local_visible.json")));
        Assert.False(File.Exists(Path.Combine(org, "local_hidden.json")));

        var file = Path.Combine(GraftPaths.OwnData, "session-records.json");
        var state = SessionRecordState.Load(file);
        state.Records["hidden"] = WindowsPaths.Resolve(org);
        state.Save(file);
        for (var pass = 0; pass < 2; pass++)
            Assert.Empty(Graft.FileMissingSessionRecords([profile], () => false));
        state = SessionRecordState.Load(file);
        Assert.Contains("hidden", state.Records.Keys);
        Assert.Empty(state.Vanished);
        Assert.Empty(state.Withdrawn);
        File.WriteAllText(torn, repaired);
        File.SetLastWriteTimeUtc(torn, stamp);
        contents = Graft.SessionStoreContents();
        Assert.Single(contents.Stores);
        Assert.Contains("hidden", contents.Records.Keys);
    }

    [Fact(DisplayName = "a linked account does not let filing or refreshing write into a different profile")]
    public void RedirectedFiling()
    {
        if (!OperatingSystem.IsWindows()) return;
        Graft.ResetCachesForTests();
        var profile = Profile("Claude", "account", "org");
        var other = Profile("Other", "account", "org");
        Transcript("existing", "Before");
        var facts = Assert.Single(Graft.FileMissingSessionRecords([profile], () => false));
        var account = Path.Combine(profile, "claude-code-sessions", "account");
        var target = Path.Combine(other, "claude-code-sessions", "account");
        var record = Path.Combine(target, "org", "local_existing.json");
        File.WriteAllText(record, "private");
        Directory.Delete(account, recursive: true);
        Junction.Create(account, target);
        Assert.False(Graft.MayFileRecords(Path.Combine(account, "org"), new HashSet<string> { WindowsPaths.Resolve(Path.Combine(target, "org")) }));
        Assert.False(Graft.RewriteSessionRecord(facts, profile));
        Assert.False(Graft.WriteSessionRecord(facts with { CliSessionId = "new" }, profile));
        Assert.Equal("private", File.ReadAllText(record));
        Assert.False(File.Exists(Path.Combine(target, "org", "local_new.json")));
    }

    [Fact(DisplayName = "not knowing which Claudes are running counts as one running")]
    public void UnknownProcessesCountAsRunning()
    {
        var saved = ClaudeProcesses.Enumerate;
        ClaudeProcesses.Enumerate = () => throw new IOException("fixture refusal");
        try { Assert.True(ClaudeProcesses.AnyDesktopRunning()); }
        finally { ClaudeProcesses.Enumerate = saved; }
    }

    [Fact(DisplayName = "the state lock can be taken again by the thread already holding it")]
    public void StateLockIsReentrant()
    {
        Assert.Equal(3, StateLock.Run(() => StateLock.Run(() => 3)));
    }

    [Fact(DisplayName = "a pass waits for another thread holding the state lock")]
    public async Task StateLockSerializesThreads()
    {
        var inside = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var release = new ManualResetEventSlim();
        var holder = Task.Run(() => StateLock.Run(() => { inside.SetResult(); release.Wait(); }));
        Task<int> second;
        try
        {
            await inside.Task.WaitAsync(TimeSpan.FromSeconds(10));
            second = Task.Run(() => { started.SetResult(); return StateLock.Run(() => 1); });
            await started.Task.WaitAsync(TimeSpan.FromSeconds(10));
            await Task.Delay(200);
            Assert.False(second.IsCompleted);
        }
        finally { release.Set(); await holder; }
        Assert.Equal(1, await second);
    }

    /// Holds the state lock on another thread until the returned handle is disposed.
    private static IDisposable HoldStateLock()
    {
        var inside = new ManualResetEventSlim();
        var release = new ManualResetEventSlim();
        var holder = Task.Run(() => StateLock.Run(() => { inside.Set(); release.Wait(); }));
        inside.Wait();
        return new Released(() => { release.Set(); holder.Wait(); inside.Dispose(); release.Dispose(); });
    }

    private sealed class Released(Action release) : IDisposable
    {
        public void Dispose() => release();
    }

    [Fact(DisplayName = "a pass that cannot get the state lock runs nothing and says it was busy")]
    public void BusyLockRunsNothing()
    {
        StateLock.Patience = TimeSpan.FromMilliseconds(200);
        var ran = false;
        using (HoldStateLock())
            Assert.Throws<StateBusyException>(() => StateLock.Run(() => ran = true));
        Assert.False(ran);
    }

    [Fact(DisplayName = "a busy lock leaves the thread able to take it once it is free")]
    public void BusyLockLeavesThreadClean()
    {
        StateLock.Patience = TimeSpan.FromMilliseconds(200);
        using (HoldStateLock())
            Assert.Throws<StateBusyException>(() => StateLock.Run(() => 0));
        StateLock.Patience = TimeSpan.FromSeconds(20);
        StateLock.Run(() =>
        {
            // Only a lock really taken keeps another thread out.
            var other = Task.Run(() => StateLock.Run(() => 1));
            Assert.False(other.Wait(200));
            return 0;
        });
    }

    [Theory(DisplayName = "a busy state pass or launcher refuses deletion before changing the list or the folder")]
    [InlineData("state")]
    [InlineData("launcher")]
    [InlineData("mutex")]
    public async Task BusyDeletion(string held)
    {
        var store = new ShortcutStore();
        var work = Shortcut.New("Work", source: ShortcutSource.Own);
        store.Add(work);
        Directory.CreateDirectory(work.ProfileDir);
        var file = Path.Combine(GraftPaths.OwnData, "shortcuts.json");
        var bytes = File.ReadAllBytes(file);
        ClaudeProcesses.Enumerate = () => [];
        var inside = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var release = new ManualResetEventSlim();
        void Hold() { inside.SetResult(); release.Wait(); }
        var holder = Task.Run(() =>
        {
            if (held == "state") StateLock.Run(Hold);
            else if (held == "launcher") SidebarSync.WithLaunchLock(Hold);
            else
            {
                using var mutex = new Mutex(false, SidebarSync.LaunchLockName);
                mutex.WaitOne();
                try { Hold(); }
                finally { mutex.ReleaseMutex(); }
            }
        });
        try
        {
            await inside.Task.WaitAsync(TimeSpan.FromSeconds(10));
            var attempt = Task.Run(() => Record.Exception(() => store.Delete(work.Id, deletingProfile: true)));
            Assert.IsType<StateBusyException>(await attempt.WaitAsync(TimeSpan.FromSeconds(3)));
            Assert.Equal(bytes, File.ReadAllBytes(file));
            Assert.True(Directory.Exists(work.ProfileDir));
            Assert.Same(work, store.Get(work.Id));
            Assert.Empty(Directory.GetFiles(GraftPaths.OwnData, "*.bak"));
        }
        finally { release.Set(); await holder; }
        Assert.Null(store.Delete(work.Id, deletingProfile: true));
        Assert.False(Directory.Exists(work.ProfileDir));
    }

    [Theory(DisplayName = "a locked mirror file keeps both the shortcut and the profile until removal can be retried")]
    [InlineData(false)][InlineData(true)]
    public void LockedMirrorRemoval(bool deletingProfile)
    {
        if (!OperatingSystem.IsWindows()) return;
        ClaudeProcesses.Enumerate = () => [];
        var store = new ShortcutStore();
        var source = Shortcut.New("Source", source: ShortcutSource.Own);
        var borrower = Shortcut.New("Borrower", source: ShortcutSource.Of(source.Id));
        store.Add(source);
        store.Add(borrower);
        var theirs = Path.Combine(source.ProfileDir, "claude-code-sessions", "account", "org");
        var mine = Path.Combine(borrower.ProfileDir, "claude-code-sessions", "account", "org");
        Directory.CreateDirectory(theirs);
        Directory.CreateDirectory(mine);
        var chat = Path.Combine(theirs, "local_first.json");
        File.WriteAllText(chat, "{}");
        Graft.MirrorChatFolders(mine, theirs);
        Assert.Single(Graft.LoadMirrorState().Pairs);
        var list = Path.Combine(GraftPaths.OwnData, "shortcuts.json");
        var mirrors = Path.Combine(GraftPaths.OwnData, "mirrored-chats.json");
        var listBefore = File.ReadAllBytes(list);
        var mirrorsBefore = File.ReadAllBytes(mirrors);
        using (File.Open(mirrors, FileMode.Open, FileAccess.Read, FileShare.Read))
            Assert.True(Record.Exception(() => store.Delete(source.Id, deletingProfile)) is IOException or UnauthorizedAccessException);
        Assert.Equal(listBefore, File.ReadAllBytes(list));
        Assert.Equal(mirrorsBefore, File.ReadAllBytes(mirrors));
        Assert.Equal("{}", File.ReadAllText(chat));
        Assert.NotNull(store.Get(source.Id));
        Assert.Equal(source.Id, store.Get(borrower.Id)!.Source.ShortcutId);
        Assert.Empty(Directory.GetFiles(GraftPaths.OwnData, "*.bak"));

        Assert.Null(store.Delete(source.Id, deletingProfile));
        Assert.Empty(Graft.LoadMirrorState().Pairs);
        Assert.Equal(SourceKind.Own, new ShortcutStore().Get(borrower.Id)!.Source.Kind);
        Assert.Equal(!deletingProfile, File.Exists(chat));
        File.WriteAllText(Path.Combine(mine, "local_new.json"), "{}");
        Graft.MirrorKnownPairs();
        Assert.False(File.Exists(Path.Combine(theirs, "local_new.json")));
    }

    [Fact(DisplayName = "a failed link write leaves only the previous installation eligible for repair")]
    public void RetryMovedLink()
    {
        var store = new ShortcutStore();
        var work = Shortcut.New("Work", "Old  Work", ShortcutSource.Own);
        work.InstalledName = work.Name;
        store.Add(work);
        Directory.CreateDirectory(work.ProfileDir);
        ClaudeProcesses.Enumerate = () => [];
        var edited = work.Copy();
        edited.Folder = "New Work";
        Assert.Equal(Graft.ProfileMove.Moved, Graft.MoveProfileFolder(work.Folder, edited.Folder,
            () => store.UpdateProfile(edited)));

        // The link could not be written, so no installation was recorded before the next launch.
        store = new ShortcutStore();
        var retry = store.Get(work.Id)!;
        var previous = store.LastInstallation(retry);
        Assert.True(retry.InstallationPending);
        Assert.Equal(edited.Folder, retry.Folder);
        Assert.True(retry.OwnsNamedLink(work.LinkArguments(), previous));
        Assert.False(retry.OwnsNamedLink("Other", previous));
        Assert.False(retry.OwnsNamedLink(work.LinkArguments(), Shortcut.New(work.Name, work.Folder)));
        var renamed = retry.Copy();
        renamed.Name = "Design";
        Assert.False(renamed.OwnsNamedLink(work.LinkArguments(), previous));

        var other = Shortcut.New("Other", work.Folder);
        store.Add(other);
        Assert.Null(store.LastInstallation(retry));
        store.Delete(other.Id);
        store.RecordInstallation(retry);
        store.Load();
        Assert.False(store.Get(work.Id)!.InstallationPending);
        Assert.False(retry.OwnsNamedLink(work.LinkArguments(), store.LastInstallation(store.Get(work.Id))));
    }

    [Fact(DisplayName = "an Open waiting on a moved shortcut cannot recreate or start the previous profile")]
    public void StaleOpen()
    {
        var store = new ShortcutStore();
        var work = Shortcut.New("Work", source: ShortcutSource.Own);
        store.Add(work);
        var old = store.ConfigFor(work);
        var edited = work.Copy();
        edited.Folder = "New Work";
        var started = new List<string>();
        Launcher.Starter = (profile, _) => started.Add(profile);
        var checkedProcesses = false;
        ClaudeProcesses.Enumerate = () =>
        {
            if (!checkedProcesses) store.Update(edited);
            checkedProcesses = true;
            return [];
        };
        Launcher.Open(old);
        Assert.True(checkedProcesses);
        Assert.Empty(started);
        Assert.False(Directory.Exists(work.ProfileDir));
    }

    [Fact(DisplayName = "a blocked deletion rollback leaves the original list for recovery and pauses further saves")]
    public void DeletionRollbackBlocked()
    {
        if (!OperatingSystem.IsWindows()) return;
        var store = new ShortcutStore();
        var work = Shortcut.New("Work", source: ShortcutSource.Own);
        store.Add(work);
        Directory.CreateDirectory(work.ProfileDir);
        var file = Path.Combine(GraftPaths.OwnData, "shortcuts.json");
        var before = File.ReadAllBytes(file);
        FileStream? held = null;
        ClaudeProcesses.Enumerate = () =>
        {
            held = File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read);
            throw new IOException("process list unavailable");
        };
        IOException error;
        try { error = Assert.Throws<IOException>(() => store.Delete(work.Id, deletingProfile: true)); }
        finally { held?.Dispose(); }
        var backup = Assert.Single(Directory.GetFiles(GraftPaths.OwnData, "*.bak"));
        Assert.Contains(backup, error.Message);
        Assert.Equal(before, File.ReadAllBytes(backup));
        Assert.True(Directory.Exists(work.ProfileDir));
        var warning = store.LoadError;
        Assert.NotNull(warning);
        store.Load();
        Assert.Equal(warning, store.LoadError);
        Assert.Throws<UnreadableStateException>(() => store.Save());
        Assert.Throws<UnreadableStateException>(() => store.Add(Shortcut.New("New")));
        File.Move(backup, file, overwrite: true);
        store.Load();
        Assert.Null(store.LoadError);
        Assert.NotNull(store.Get(work.Id));
    }

    [Fact(DisplayName = "an old link cannot recreate a folder removed while Open was waiting")]
    public void UnknownFolderDisappears()
    {
        var folder = _temp.Dir("profiles", "retired");
        Launcher.Starter = (_, _) => throw new InvalidOperationException("the removed folder was launched");
        ClaudeProcesses.Enumerate = () =>
        {
            if (Directory.Exists(folder)) Directory.Delete(folder);
            return [];
        };
        Launcher.OpenByFolder("retired");
        Assert.False(Directory.Exists(folder));
    }

    [Fact(DisplayName = "a linked or missing lender cannot redirect or undo chat sharing from either the editor or Open")]
    public void InvalidLender()
    {
        var store = new ShortcutStore();
        var source = Shortcut.New("Source");
        var work = Shortcut.New("Work", source: ShortcutSource.Of(source.Id));
        store.Add(work);
        Launcher.Starter = (_, _) => throw new InvalidOperationException("the invalid shortcut was launched");
        ClaudeProcesses.Enumerate = () => [];
        void Check()
        {
            var config = store.ConfigFor(work);
            Assert.Throws<UnreadableStateException>(() => Graft.Apply(config));
            Launcher.Open(config);
            Assert.False(Directory.Exists(work.ProfileDir));
        }
        Check();
        store.Add(source);
        Junction.Create(source.ProfileDir, _temp.Dir("somewhere-else"));
        Check();
    }

    [Fact(DisplayName = "a Claude that opened after the editor checked it stops the folder move")]
    public void OpenDuringMove()
    {
        var work = _temp.Dir("profiles", "work");
        ClaudeProcesses.Enumerate = () => [(1, $@"C:\AnthropicClaude\app-1.0\claude.exe --user-data-dir=""{work}""")];
        Assert.Equal(Graft.ProfileMove.Failed, Graft.MoveProfileFolder("work", "research"));
        Assert.True(Directory.Exists(work));
        Assert.False(Directory.Exists(GraftPaths.Profile("research")));
    }

    [Fact(DisplayName = "opening a profile while the state lock is held still opens it and touches no state")]
    public void OpenWhileBusyStillOpens()
    {
        StateLock.Patience = TimeSpan.FromMilliseconds(200);
        ClaudeProcesses.Enumerate = () => [];
        var started = new List<string>();
        Launcher.Starter = (profile, _) => started.Add(profile);
        Directory.CreateDirectory(GraftPaths.OwnData);
        var mirror = Path.Combine(GraftPaths.OwnData, "mirrored-chats.json");
        var records = Path.Combine(GraftPaths.OwnData, "session-records.json");
        File.WriteAllText(mirror, "{\"pairs\":[]}");
        File.WriteAllText(records, "{\"records\":{}}");
        var before = (File.ReadAllBytes(mirror), File.ReadAllBytes(records));
        var main = _temp.Dir("profiles", "Claude");
        var work = _temp.Dir("profiles", "Claude-Work");

        using (HoldStateLock())
            Launcher.Open(new GraftConfig { ProfileDir = work, SourceDir = main });

        Assert.Equal(new[] { work }, started);
        Assert.Equal(before.Item1, File.ReadAllBytes(mirror));
        Assert.Equal(before.Item2, File.ReadAllBytes(records));
    }

    [Fact(DisplayName = "a profile first opened while busy is shared on the next pass without losing what Claude wrote")]
    public void FirstOpenWhileBusyIsSharedLater()
    {
        StateLock.Patience = TimeSpan.FromMilliseconds(200);
        ClaudeProcesses.Enumerate = () => [];
        Launcher.Starter = (_, _) => { };
        Graft.ResetCachesForTests();
        var main = Profile("Claude", "AAAA", "ORG-A");
        File.WriteAllText(Path.Combine(main, "claude-code-sessions", "AAAA", "ORG-A", "local_shared.json"), "{}");
        var work = Profile("Claude-Work", "BBBB", "ORG-B");
        var config = new GraftConfig { ProfileDir = work, SourceDir = main };

        using (HoldStateLock())
            Launcher.Open(config);
        // What Claude makes on a first open: its own chat and a folder beneath it.
        var own = Path.Combine(work, "claude-code-sessions", "BBBB", "ORG-B");
        File.WriteAllText(Path.Combine(own, "local_mine.json"), "{}");
        Directory.CreateDirectory(Path.Combine(own, "local_mine"));
        File.WriteAllText(Path.Combine(own, "local_mine", "audit.jsonl"), "{}");

        Graft.Apply(config);

        Assert.True(File.Exists(Path.Combine(own, "local_shared.json")));
        Assert.True(File.Exists(Path.Combine(own, "local_mine.json")));
        var stash = Path.Combine(work, "claude-code-sessions", "BBBB", ".ORG-B.graft-own");
        Assert.True(File.Exists(Path.Combine(stash, "local_mine.json")));
        Assert.True(File.Exists(Path.Combine(stash, "local_mine", "audit.jsonl")));
    }

    private string Profile(string name, string account, string org)
    {
        var profile = _temp.Dir("profiles", name);
        File.WriteAllText(Path.Combine(profile, "config.json"), $"{{\"lastKnownAccountUuid\":\"{account}\"}}");
        foreach (var store in GraftPaths.ChatStoreNames)
            Directory.CreateDirectory(Path.Combine(profile, store, account, org));
        return profile;
    }
}
