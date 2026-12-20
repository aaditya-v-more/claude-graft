using System.Text.Json;
using System.Text.Json.Serialization;

namespace ClaudeGraft.Core;

/// <summary>
/// What both sides of a mirrored pair agreed on last time, so a later pass can
/// tell a record somebody edited from one somebody deleted. Without a baseline
/// the two look identical: a name on one side and not the other.
/// </summary>
public sealed class MirrorState
{
    /// Pair of folders, then record name, then the digest both held.
    [JsonPropertyName("pairs")]
    public Dictionary<string, Dictionary<string, string>> Pairs { get; set; } = new();

    [JsonPropertyName("retiring"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public List<string>? Retiring { get; set; }

    private static readonly JsonSerializerOptions Options = new() { WriteIndented = false };

    public static MirrorState Load(string path)
    {
        var state = StateFile.Read<MirrorState>(path, Options);
        if (state.Pairs is null || state.Pairs.Values.Any(v => v is null))
            throw new UnreadableStateException(path, null);
        if (state.Retiring is { } interrupted)
        {
            // Pruning may have stopped halfway. Refill missing copies instead of forwarding deletions.
            foreach (var key in interrupted)
            {
                if (key is null || Graft.PairHalves(key) is null || !state.Pairs.TryAdd(key, new()))
                    throw new UnreadableStateException(path, null);
            }
            state.Retiring = null;
        }
        return state;
    }

    public bool Save(string path)
    {
        try { Replace(path, null); return true; }
        catch { return false; }
    }

    internal void Replace(string path, string? backup)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        AtomicWrite.Replace(path, tmp => File.WriteAllBytes(tmp, JsonSerializer.SerializeToUtf8Bytes(this, Options)), backup);
    }
}

public static partial class Graft
{
    private static string MirrorStateFile => Path.Combine(GraftPaths.OwnData, "mirrored-chats.json");

    public static MirrorState LoadMirrorState() => MirrorState.Load(MirrorStateFile);

    public static bool SaveMirrorState(MirrorState state)
    {
        var saved = false;
        SidebarSync.WithLaunchLock(held =>
        {
            // Only sidebar cleanup needs the launch lock. Both cleanups depend on the saved pairs.
            saved = state.Save(MirrorStateFile);
            if (!saved) return;
            ForgetRecordBaselines(state.Pairs.Keys);
            if (held) SidebarSync.ForgetPairsLocked();
        });
        return saved;
    }

    /// A byte no path can contain, so the two halves of a key always come back
    /// apart the way they went together.
    public const string PairSeparator = "\0";

    public static string PairKey(string one, string other) =>
        Fs.Resolve(one) + PairSeparator + Fs.Resolve(other);

    // Roaming itself may be redirected. Nothing underneath it may silently change owners.
    internal static bool Unredirected(string path)
    {
        try
        {
            var root = GraftPaths.ProfilesRoot;
            var expected = Path.GetFullPath(Path.GetRelativePath(root, path), WindowsPaths.Resolve(root));
            return !Fs.IsReparsePoint(path) && Fs.SamePath(WindowsPaths.Resolve(path), expected);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { return false; }
    }

    /// <summary>
    /// The two halves of a key, in the roles they were written in — the
    /// borrowing folder first, because <see cref="MirrorChatFolders"/> is only
    /// ever called with the profile's own folder ahead of the one it is
    /// borrowing from. That order is the only record of which side is which:
    /// after a merge both folders hold the same bytes, and nothing on disk tells
    /// a lender from a borrower.
    /// </summary>
    public static (string borrower, string source)? PairHalves(string key)
    {
        var halves = key.Split(PairSeparator);
        if (halves.Length != 2 || !halves.All(Path.IsPathRooted)) return null;
        return (halves[0], halves[1]);
    }

    public static (string one, string other)? PairFolders(string key) => PairHalves(key);

    /// Every pair with a half at or inside this folder, whichever half it is.
    /// For the cases where both roles are equally finished: a profile deleted, a
    /// shortcut deleted. Undoing a graft is not one of them.
    public static List<string> MirrorPairsUnder(string folder) =>
        MirrorPairsMatching(folder, borrowingHalfOnly: false);

    /// Every pair this folder borrows through: the half its own Claude reads and
    /// writes, never the half it is lending to somebody else — which is also the
    /// question "has mirroring been set up here before", asked of the state file
    /// rather than the stash, because a profile that had nothing to put away
    /// leaves no stash and would otherwise look new for ever.
    public static List<string> MirrorPairsBorrowedBy(string folder) =>
        MirrorPairsMatching(folder, borrowingHalfOnly: true);

    private static List<string> MirrorPairsMatching(string folder, bool borrowingHalfOnly, MirrorState? state = null)
    {
        // A replaced folder must not retire the pairs of its junction's target.
        var path = Path.GetFullPath(folder);
        var childPrefix = path + Path.DirectorySeparatorChar;
        return (state ?? LoadMirrorState()).Pairs.Keys.Where(key =>
        {
            if (PairHalves(key) is not (string borrower, string source)) return false;
            var sides = borrowingHalfOnly ? new[] { borrower } : new[] { borrower, source };
            return sides.Any(s => Fs.SamePath(s, path) || s.StartsWith(childPrefix, StringComparison.OrdinalIgnoreCase));
        }).OrderBy(k => k, StringComparer.Ordinal).ToList();
    }

    /// A stable digest of a record's bytes — FNV-1a, so the launcher and the app
    /// agree across processes on whether a file has moved, which a runtime hash
    /// would not.
    public static string Digest(byte[] data)
    {
        ulong hash = 0xcbf2_9ce4_8422_2325;
        unchecked
        {
            foreach (var b in data)
            {
                hash ^= b;
                hash *= 0x100_0000_01b3;
            }
        }
        return hash.ToString("x");
    }
}
