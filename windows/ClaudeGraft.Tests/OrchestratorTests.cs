using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

/// <summary>
/// The record sweep end to end, against a throwaway profiles root and projects
/// directory — the C# echo of the Swift suite's "Session records" section. The
/// static overrides and caches make these share process state, so they live in
/// one class (xUnit runs a class's methods in sequence) and each resets first.
/// </summary>
[Collection("GlobalState")]
public sealed class OrchestratorTests : IDisposable
{
    private readonly TempDir _t = new();
    private const string Account = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
    private const string Org = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";

    public OrchestratorTests()
    {
        GraftPaths.ProfilesRootOverride = _t.Dir("root");
        GraftPaths.ClaudeProjectsOverride = _t.Dir("projects");
        Graft.ResetCachesForTests();
    }

    public void Dispose()
    {
        GraftPaths.ProfilesRootOverride = null;
        GraftPaths.ClaudeProjectsOverride = null;
        _t.Dispose();
    }

    // No Claude window is up in a test, so the quiet window is skipped and a
    // settled transcript files at once.
    private static readonly Func<bool> NothingRunning = () => false;

    private string MakeProfile(string name, string account = Account, string org = Org)
    {
        var profile = Path.Combine(GraftPaths.ProfilesRoot, name);
        Directory.CreateDirectory(profile);
        File.WriteAllText(Path.Combine(profile, "config.json"),
            $"{{\"lastKnownAccountUuid\":\"{account}\"}}");
        foreach (var store in GraftPaths.ChatStoreNames)
            Directory.CreateDirectory(Path.Combine(profile, store, account, org));
        return profile;
    }

    private void MakeTranscript(string session, string account = Account, string org = Org,
        string? title = null, bool spoke = true, string last = "2026-08-29T17:00:10.000Z")
    {
        var dir = Path.Combine(GraftPaths.ClaudeProjects, "proj");
        Directory.CreateDirectory(dir);
        var lines = new List<string>
        {
            $"{{\"type\":\"bridge-session\",\"sessionId\":\"{session}\",\"bridgeSessionId\":\"cse_01\"," +
            $"\"ownerAccountUuid\":\"{account}\",\"ownerOrganizationUuid\":\"{org}\"}}",
        };
        if (spoke)
        {
            lines.Add("{\"promptId\":\"p1\",\"cwd\":\"C:\\\\w\",\"permissionMode\":\"auto\",\"gitBranch\":\"main\"," +
                      "\"type\":\"user\",\"message\":{\"role\":\"user\"},\"timestamp\":\"2026-08-29T17:00:00.000Z\"}");
            lines.Add("{\"cwd\":\"C:\\\\w\",\"type\":\"assistant\",\"message\":{\"model\":\"claude-opus-5\"}," +
                      $"\"timestamp\":\"{last}\",\"effort\":\"max\"}}");
        }
        else
        {
            lines.Add($"{{\"cwd\":\"C:\\\\w\",\"type\":\"file-history-summary\",\"timestamp\":\"{last}\"}}");
        }
        if (title is not null)
            lines.Add($"{{\"type\":\"custom-title\",\"customTitle\":\"{title}\"}}");
        File.WriteAllText(Path.Combine(dir, session + ".jsonl"), string.Join("\n", lines) + "\n");
    }

    private static string RecordPath(string profile, string session, string account = Account, string org = Org) =>
        Path.Combine(profile, "claude-code-sessions", account, org, $"local_{session}.json");

    [Fact(DisplayName = "a transcript with no record is filed into the profile holding its account")]
    public void FilesMissing()
    {
        var profile = MakeProfile("Claude");
        MakeTranscript("sess1", title: "Recovered");

        var filed = Graft.FileMissingSessionRecords(new[] { profile }, NothingRunning);

        Assert.Single(filed);
        Assert.Equal("sess1", filed[0].CliSessionId);
        Assert.True(File.Exists(RecordPath(profile, "sess1")));
        Assert.Contains("\"title\":\"Recovered\"", File.ReadAllText(RecordPath(profile, "sess1")));
        // The recovered record carries the model and effort the transcript held,
        // not the defaults — the bug the parser test also guards, seen end to end.
        Assert.Contains("\"model\":\"claude-opus-5\"", File.ReadAllText(RecordPath(profile, "sess1")));
    }

    [Fact(DisplayName = "filing a record leaves the chat's title out of diagnostics.log")]
    public void FilingLogsNoTitle()
    {
        var profile = MakeProfile("Claude");
        MakeTranscript("sess-quiet", title: "Plans nobody should read");

        Assert.Single(Graft.FileMissingSessionRecords(new[] { profile }, NothingRunning));

        var log = File.ReadAllText(Diagnostics.LogFile);
        Assert.Contains("\"session\":\"sess-quiet\"", log);
        Assert.DoesNotContain("Plans nobody should read", log);
    }

    [Fact(DisplayName = "the sweep removes its old browser permission override only from a record it still owns")]
    public void MigratesAuthoredPermissions()
    {
        var profile = MakeProfile("Claude");
        MakeTranscript("kept");
        MakeTranscript("changed");
        Graft.FileMissingSessionRecords(new[] { profile }, NothingRunning);

        string Older(string name)
        {
            var current = File.ReadAllText(RecordPath(profile, name));
            Assert.DoesNotContain("chromePermissionMode", current);
            return current.Replace("\"completedTurns\"", "\"chromePermissionMode\":\"skip_all_permission_checks\",\"completedTurns\"");
        }
        File.WriteAllText(RecordPath(profile, "kept"), Older("kept"));
        var changed = Older("changed").Replace("\"titleSource\":\"auto\"", "\"titleSource\":\"user\"");
        File.WriteAllText(RecordPath(profile, "changed"), changed);
        Graft.FileMissingSessionRecords(new[] { profile }, NothingRunning);
        Assert.DoesNotContain("chromePermissionMode", File.ReadAllText(RecordPath(profile, "kept")));
        Assert.Contains("\"permissionMode\":\"auto\"", File.ReadAllText(RecordPath(profile, "kept")));
        Assert.Equal(changed, File.ReadAllText(RecordPath(profile, "changed")));
    }

    [Fact(DisplayName = "an open-and-close with nothing said is never filed")]
    public void SkipsEmpty()
    {
        var profile = MakeProfile("Claude");
        MakeTranscript("empty", spoke: false);
        Assert.Empty(Graft.FileMissingSessionRecords(new[] { profile }, NothingRunning));
        Assert.False(File.Exists(RecordPath(profile, "empty")));
    }

    [Fact(DisplayName = "a session a deletion marker names is withdrawn, not filed")]
    public void WithdrawnByMarker()
    {
        var profile = MakeProfile("Claude");
        MakeTranscript("gone", title: "Deleted");
        // The marker Claude leaves is named for the session.
        File.WriteAllText(Path.Combine(profile, "claude-code-sessions", Account, Org, "deleted_gone"), "0");

        Assert.Empty(Graft.FileMissingSessionRecords(new[] { profile }, NothingRunning));
        Assert.False(File.Exists(RecordPath(profile, "gone")));
    }

    [Fact(DisplayName = "a record already on disk is not filed a second time")]
    public void NoDoubleFile()
    {
        var profile = MakeProfile("Claude");
        MakeTranscript("has", title: "Already");
        File.WriteAllText(RecordPath(profile, "has"), "{\"cliSessionId\":\"has\"}");

        Assert.Empty(Graft.FileMissingSessionRecords(new[] { profile }, NothingRunning));
        // The pre-existing record is untouched, not overwritten.
        Assert.Equal("{\"cliSessionId\":\"has\"}", File.ReadAllText(RecordPath(profile, "has")));
    }

    [Fact(DisplayName = "a warm transcript is held back while any Claude window is up")]
    public void HeldWhileRunning()
    {
        // The profile holding the account is not signed in as anyone running —
        // the window that would record this warm session is on another account —
        // and it is still held, because any window at all may be the one about to
        // write the record. Asking only after the owner's account filed the stray
        // duplicate this guards.
        var profile = MakeProfile("Claude");
        // last activity now, so it falls inside the quiet window.
        MakeTranscript("warm", last: DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fffZ"));

        var filed = Graft.FileMissingSessionRecords(new[] { profile }, anyDesktopRunning: () => true);
        Assert.Empty(filed);
        Assert.False(File.Exists(RecordPath(profile, "warm")));
    }

    [Fact(DisplayName = "a sweep does not rebuild an organization folder inside a store this app emptied")]
    public void RefusesStashedStore()
    {
        var profile = MakeProfile("Claude");
        MakeTranscript("borrowed", title: "Borrowed");

        // Exactly what a same-account first pass leaves: the store moved aside,
        // an empty one built where it was.
        var store = Path.Combine(profile, "claude-code-sessions");
        Directory.Move(store, Path.Combine(profile, ".claude-code-sessions.graft-own"));
        Directory.CreateDirectory(store);

        Graft.FileMissingSessionRecords(new[] { profile }, NothingRunning);

        Assert.False(Directory.Exists(Path.Combine(store, Account, Org)));
        // and the real history stays where the graft put it, in the stash.
        Assert.True(Directory.Exists(
            Path.Combine(profile, ".claude-code-sessions.graft-own", Account, Org)));
    }
}
