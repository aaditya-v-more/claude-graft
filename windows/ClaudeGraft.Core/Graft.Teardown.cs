namespace ClaudeGraft.Core;

public static partial class Graft
{
    /// Stop mirroring anything belonging to a profile, without moving a file.
    /// The pairs outlive the graft that made them — they are the keys of a state
    /// file every launcher reads — so a deleted or returned profile leaves a pair
    /// that would go on being squared up by whichever profile opened next.
    public static void ForgetMirrors(string profile) => ForgetMirrors(profile, null);

    private static void ForgetMirrors(string profile, Action? removeProfile) =>
        StateLock.Run(() => SidebarSync.WithLaunchLock(held =>
        {
            if (!held) throw new StateBusyException();
            ForgetMirrorsUnlocked(profile, removeProfile);
        }));

    private static void ForgetMirrorsUnlocked(string profile, Action? removeProfile)
    {
        var state = LoadMirrorState();
        var stale = MirrorPairsMatching(profile, borrowingHalfOnly: false, state);
        if (stale.Count == 0) { removeProfile?.Invoke(); return; }
        foreach (var key in stale) state.Pairs.Remove(key);
        // No profile may disappear while its old pairs can still sync. Keep the baselines until deletion succeeds.
        var backup = removeProfile is null ? null : MirrorStateFile + "." + Guid.NewGuid().ToString("N") + ".bak";
        state.Replace(MirrorStateFile, backup);
        if (removeProfile is not null)
        {
            try { removeProfile(); }
            catch
            {
                File.Move(backup!, MirrorStateFile, overwrite: true);
                throw;
            }
            try { File.Delete(backup!); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        ForgetRecordBaselines(state.Pairs.Keys);
        SidebarSync.ForgetPairsLocked();
        Diagnostics.Note("mirror.forget", new Dictionary<string, object?>
        {
            ["profile"] = Path.GetFileName(profile), ["pairs"] = stale.Count,
        });
    }

    private static bool PreparePairs(string store, IEnumerable<string> live, out HashSet<string> paired)
    {
        paired = new(StringComparer.OrdinalIgnoreCase);
        // Resolving an old store-wide junction would retire the lender's own pairs.
        if (Junction.IsLink(store)) return true;
        var kept = live.ToHashSet();
        var stale = new List<string>();
        // Every borrower counts, even one whose organization has yet to appear on the new account.
        foreach (var key in MirrorPairsBorrowedBy(store))
        {
            if (PairFolders(key) is not (string folder, _)) continue;
            paired.Add(folder);
            if (!kept.Contains(key)) stale.Add(key);
        }
        if (stale.Count == 0) return true;
        var complete = TryHandBack(stale, switching: true, out var returned);
        Diagnostics.Note(complete ? "mirror.repair" : "mirror.repair.deferred", new Dictionary<string, object?>
        {
            ["store"] = store, ["pairs"] = stale.Count, ["returned"] = returned,
        });
        return complete;
    }

    // Directory.Exists also reports false when access is denied. Only absence is safe to skip.
    private static bool DirectoryPresent(string path)
    {
        try { return File.GetAttributes(path).HasFlag(FileAttributes.Directory); }
        catch (IOException e) when (e is FileNotFoundException or DirectoryNotFoundException) { return false; }
    }

    private static HashSet<string> MirroredNames(string folder) =>
        Directory.EnumerateFileSystemEntries(folder).Select(path => Path.GetFileName(path)!)
            .Where(IsMirrored).ToHashSet(StringComparer.OrdinalIgnoreCase);

    private static HashSet<string> BorrowedNames(string mine)
    {
        var names = MirroredNames(mine);
        var store = Path.GetDirectoryName(Path.GetDirectoryName(mine)!)!;
        foreach (var stash in StashLocations(mine, store))
            if (DirectoryPresent(stash)) names.ExceptWith(MirroredNames(stash));
        return names;
    }

    private static bool SameCopy(string mine, string theirs, string name)
    {
        if (Fs.IsReparsePoint(Path.Combine(mine, name)) || Fs.IsReparsePoint(Path.Combine(theirs, name))) return false;
        var here = File.ReadAllBytes(Path.Combine(mine, name));
        var there = File.ReadAllBytes(Path.Combine(theirs, name));
        return MirrorData(here).AsSpan().SequenceEqual(MirrorData(there));
    }

    private static bool CanReturnCopies(string mine, string theirs) =>
        Unredirected(mine) && Unredirected(theirs) && !Fs.SamePath(ProfileOfChatFolder(mine), ProfileOfChatFolder(theirs));

    private static bool TryHandBack(List<string> keys, bool switching, out int removed)
    {
        removed = 0;
        if (keys.Count == 0) return true;
        var ready = new List<(string mine, string theirs)>();
        foreach (var key in keys)
        {
            if (PairFolders(key) is not (string mine, string theirs)) continue;
            try
            {
                if (!DirectoryPresent(mine)) continue;
                if (!CanReturnCopies(mine, theirs))
                {
                    if (switching) return false;
                    continue;
                }
                if (!DirectoryPresent(theirs))
                {
                    // An orphan may be the only copy. Keep it local until its source returns.
                    if (switching && BorrowedNames(mine).Count > 0) return false;
                    continue;
                }
                MirrorChatFolders(mine, theirs);
                if (switching)
                {
                    // An incomplete pass must not carry an unverified copy to a different account.
                    var names = MirroredNames(mine);
                    if (!names.SetEquals(MirroredNames(theirs)) || !names.All(n => SameCopy(mine, theirs, n)))
                        return false;
                }
                if (BorrowedNames(mine).Count > 0) ready.Add((mine, theirs));
            }
            catch (Exception e) when (e is UnauthorizedAccessException || e is IOException and not UnreadableStateException)
            {
                if (switching) return false;
            }
        }

        // Pruning under the old baseline would turn a failed save into deletions on the next sync.
        var state = LoadMirrorState();
        foreach (var key in keys) state.Pairs.Remove(key);
        if (switching && ready.Count > 0) state.Retiring = keys;
        if (!SaveMirrorState(state)) return false;
        foreach (var (mine, theirs) in ready)
            if (!PruneReturnedCopies(mine, theirs, ref removed) && switching) return false;
        if (state.Retiring is null) return true;
        state.Retiring = null;
        return SaveMirrorState(state);
    }

    private static bool PruneReturnedCopies(string mine, string theirs, ref int removed)
    {
        if (!CanReturnCopies(mine, theirs)) return false;
        HashSet<string> names;
        try { names = BorrowedNames(mine); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }

        var complete = true;
        foreach (var name in names)
        {
            try
            {
                // Claude may have rewritten either copy while the pair was being retired.
                if (!SameCopy(mine, theirs, name)) { complete = false; continue; }
                File.Delete(Path.Combine(mine, name));
                removed++;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { complete = false; }
        }
        return complete;
    }

    public static int UnmirrorChatStores(string profile) =>
        StateLock.Run(() => TryUnmirrorChatStores(profile, out var removed) ? removed : 0);

    private static bool TryUnmirrorChatStores(string profile, out int removed)
    {
        // A lender owns its history even when this profile is not borrowing from anyone.
        var keys = MirrorPairsBorrowedBy(profile);
        if (!TryHandBack(keys, switching: false, out removed)) return false;
        if (keys.Count > 0)
            Diagnostics.Note("unmirror", new Dictionary<string, object?>
            {
                ["profile"] = Path.GetFileName(profile), ["pairs"] = keys.Count, ["copiesRemoved"] = removed,
            });
        return true;
    }

    /// Undo a graft: drop every link this profile holds so it falls back to its
    /// own storage. Real files it wrote itself are left alone.
    public static void Ungraft(string profile) =>
        StateLock.Run(() => UngraftUnlocked(profile));

    private static void UngraftUnlocked(string profile)
    {
        if (!Unredirected(profile)) return;
        Diagnostics.Note("ungraft.begin", new Dictionary<string, object?> { ["profile"] = Path.GetFileName(profile) });
        if (!TryUnmirrorChatStores(profile, out _)) return;
        foreach (var item in SharedItems)
            Unstash(Path.Combine(profile, item));
        // No longer linked, but older grafts left a link and a backup behind, so
        // the local settings file and anything stashed under it still come back.
        Unstash(Path.Combine(profile, "claude_desktop_config.json"));
        foreach (var store in GraftPaths.ChatStoreNames)
        {
            var dst = Path.Combine(profile, store);
            if (Junction.IsLink(dst)) { Unstash(dst); continue; }
            foreach (var account in SafeEntries(dst).Where(a => !a.EndsWith(StashSuffix)))
            {
                var accountDir = Path.Combine(dst, account);
                if (Junction.IsLink(accountDir)) { Unstash(accountDir); continue; }
                var orgs = SafeEntries(accountDir);
                foreach (var org in orgs.Where(o => !o.EndsWith(StashSuffix)))
                    Unstash(Path.Combine(accountDir, org));

                // If Claude removed the live folder, only its hidden sibling can name it.
                if (GraftPaths.NonAccountStoreItems.Contains(account, StringComparer.OrdinalIgnoreCase)) continue;
                foreach (var name in orgs.Where(o => o.StartsWith('.') && o.EndsWith(StashSuffix)))
                {
                    if (name.Length <= StashSuffix.Length + 1) continue;
                    var org = name[1..^StashSuffix.Length];
                    if (org.StartsWith('.') || org.EndsWith(StashSuffix) || ValidateWindowsName(org) is not null) continue;
                    var backup = Path.Combine(accountDir, name);
                    var folder = Path.Combine(accountDir, org);
                    if (Fs.Exists(folder) || Fs.IsReparsePoint(backup) || !Fs.IsDirectory(backup)) continue;
                    Move(backup, folder);
                }
            }
            // A whole store goes to the stash when both profiles are on one
            // account, and it has to come back whether a link or a real mirror
            // folder stands in its place. Only the link was ever looked for.
            Unstash(dst);
            Unstash(Path.Combine(dst, "skills-plugin"));
        }
        Diagnostics.Note("ungraft.end", new Dictionary<string, object?> { ["profile"] = Path.GetFileName(profile) });
    }
}
