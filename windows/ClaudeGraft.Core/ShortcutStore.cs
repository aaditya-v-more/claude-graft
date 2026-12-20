using System.Text.Json;

namespace ClaudeGraft.Core;

/// <summary>
/// The list of shortcuts this app keeps, in ClaudeGraft/shortcuts.json — the one
/// state file other processes read, so every write is atomic: a launcher reads
/// it to learn which profiles are this app's doing, and a plain write truncates
/// before it fills.
/// </summary>
public sealed class ShortcutStore
{
    public List<Shortcut> Shortcuts { get; private set; } = new();

    private static string File => Path.Combine(GraftPaths.OwnData, "shortcuts.json");
    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true };
    // The move callback saves on a worker while a flyout can reload on the UI thread.
    private readonly object _changes = new();

    public ShortcutStore() => Load();

    /// Set when shortcuts.json is there but will not read. The list is then
    /// empty for display, and saving it would write that emptiness over every
    /// shortcut the person has, so <see cref="Save"/> refuses.
    public string? LoadError
    {
        get => RecoveryError ?? _loadError ?? (Staging.ListUnreadable ? "shortcuts.json could not be read (staged from the debug window)." : null);
        private set => _loadError = value;
    }

    private string? _loadError;
    public string? RecoveryError { get; private set; }

    private bool Matches(List<Shortcut> shortcuts) =>
        JsonSerializer.SerializeToUtf8Bytes(shortcuts, Options)
            .SequenceEqual(JsonSerializer.SerializeToUtf8Bytes(Shortcuts, Options));

    public void Load()
    {
        lock (_changes) LoadUnlocked();
    }

    private void LoadUnlocked()
    {
        try
        {
            var shortcuts = StateFile.Read<List<Shortcut>>(File, Options);
            var ids = new HashSet<Guid>();
            if (shortcuts.Any(s => s is null || !ids.Add(s.Id) || s.Name is null || s.Folder is null
                || s.Source is null || !Enum.IsDefined(s.Source.Kind)))
                throw new UnreadableStateException(File, new JsonException("Invalid shortcut in list."));
            // The shortened list also parses. Only the original choices end a failed rollback.
            if (RecoveryError is not null && !Matches(shortcuts)) return;
            RecoveryError = null;
            Shortcuts = shortcuts;
            LoadError = null;
        }
        catch (UnreadableStateException e)
        {
            if (RecoveryError is null) Shortcuts = new();
            LoadError = e.Message;
            Diagnostics.Note("shortcuts.unreadable", new Dictionary<string, object?> { ["error"] = e.InnerException?.Message });
        }
    }

    public void Save()
    {
        EnsureWritable();
        Write(Shortcuts);
    }

    private static void Write(List<Shortcut> shortcuts, string? backup = null)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(File)!);
        var data = JsonSerializer.SerializeToUtf8Bytes(shortcuts, Options);
        AtomicWrite.Replace(File, tmp => System.IO.File.WriteAllBytes(tmp, data), backup);
    }

    public Shortcut? Get(Guid id) => Shortcuts.FirstOrDefault(s => s.Id == id);

    /// Where a shortcut actually reads its chats from, following one hop.
    public string? SourceDir(Shortcut shortcut) => shortcut.Source.Kind switch
    {
        SourceKind.Own => null,
        SourceKind.Main => GraftPaths.DefaultProfile,
        SourceKind.Shortcut => shortcut.Source.ShortcutId is Guid id ? Get(id)?.ProfileDir : null,
        _ => null,
    };

    /// The profile whose chat store a shortcut ends up reading, following the
    /// chain of sources to its end.
    public string ChatRoot(Shortcut shortcut)
    {
        var seen = new HashSet<Guid>();
        var current = shortcut;
        while (true)
        {
            switch (current.Source.Kind)
            {
                case SourceKind.Own: return current.ProfileDir;
                case SourceKind.Main: return GraftPaths.DefaultProfile;
                case SourceKind.Shortcut:
                    if (current.Source.ShortcutId is not Guid id || !seen.Add(current.Id) || Get(id) is not Shortcut next)
                        return current.ProfileDir;
                    current = next;
                    break;
                default: return current.ProfileDir;
            }
        }
    }

    /// The other profiles reading the same chat store as this one, Claude's own
    /// included; null stands for Claude's own.
    public IReadOnlyList<(string Name, string Profile)> ChatStoreNeighbours(Shortcut? shortcut)
    {
        var root = shortcut is null ? GraftPaths.DefaultProfile : ChatRoot(shortcut);
        var found = new List<(string Name, string Profile)>();
        if (shortcut is not null && Fs.SamePath(root, GraftPaths.DefaultProfile))
            found.Add(("Claude", GraftPaths.DefaultProfile));
        foreach (var other in Shortcuts.ToList())
            if (other.Id != shortcut?.Id && Fs.SamePath(ChatRoot(other), root))
                found.Add((other.Name, other.ProfileDir));
        return found;
    }

    public string Label(ShortcutSource source) => source.Kind switch
    {
        SourceKind.Own => L10n.Text("Its own chats"),
        SourceKind.Main => L10n.Text("Main Claude"),
        SourceKind.Shortcut => source.ShortcutId is Guid id ? Get(id)?.Name ?? L10n.Text("Removed shortcut") : L10n.Text("Removed shortcut"),
        _ => L10n.Text("Main Claude"),
    };

    /// What to call a profile on screen. Claude's own has no shortcut standing
    /// for it, and a folder name is not what anybody calls either of them.
    public string NameOfProfile(string profile)
    {
        if (Fs.SamePath(profile, GraftPaths.DefaultProfile)) return "Claude";
        return Shortcuts.FirstOrDefault(s => Fs.SamePath(s.ProfileDir, profile))?.Name
               ?? Path.GetFileName(profile.TrimEnd(Path.DirectorySeparatorChar));
    }

    /// Numbering starts at two, since the stock app is the first one. A name is
    /// passed over when its folder is not free: a renamed "Claude 2" keeps
    /// Claude-2, and a new "Claude 2" opened on it signed in to that account.
    public string UniqueName(string @base = "Claude")
    {
        bool Taken(string name) =>
            Shortcuts.Any(s => s.Name.Trim().Equals(name, StringComparison.OrdinalIgnoreCase))
            || !FolderIsFree(Shortcut.FolderName(name));
        var n = 2;
        var candidate = $"{@base} {n}";
        while (Taken(candidate)) candidate = $"{@base} {++n}";
        return candidate;
    }

    /// Whether a folder can go to a new shortcut without signing it in to
    /// somebody: no other shortcut has it, and no profile is on disk there.
    public bool FolderIsFree(string folder, Guid? id = null) =>
        !Shortcuts.Any(s => s.Id != id && s.Folder.Equals(folder, StringComparison.OrdinalIgnoreCase))
        && !Directory.Exists(GraftPaths.Profile(folder));

    /// The folder a name gives a shortcut not yet created, numbered past any
    /// that is not free. An emptied name gives Claude-Profile, which may be
    /// somebody's; a folder typed by hand is still taken as typed.
    public string SuggestedFolder(string name, Guid id)
    {
        var folder = Shortcut.FolderName(name);
        if (FolderIsFree(folder, id)) return folder;
        var n = 2;
        while (!FolderIsFree($"{folder}-{n}", id)) n++;
        return $"{folder}-{n}";
    }

    /// Why saving a shortcut would put it where another one is, or null. Only
    /// a new shortcut, or one whose folder is changing, is refused a folder in
    /// use, so a pair an older version left sharing one can still be untangled.
    public string? Conflict(Shortcut shortcut, Shortcut? existing)
    {
        if (Shortcut.ValidateName(shortcut.Name) is string problem) return problem;
        var others = Shortcuts.Where(s => s.Id != shortcut.Id).ToList();
        var movesHere = existing is null
            || !existing.Folder.Equals(shortcut.Folder, StringComparison.OrdinalIgnoreCase);
        if (movesHere && existing is not null)
        {
            try
            {
                if (SharesFolder(existing))
                    return L10n.Text("Another shortcut uses this profile too. Remove the extra shortcut before moving the folder.");
            }
            catch (IOException) { return L10n.Text("Could not move the profile"); }
        }
        if (movesHere && others.FirstOrDefault(s =>
                s.Folder.Equals(shortcut.Folder, StringComparison.OrdinalIgnoreCase)
                || Fs.SamePath(s.ProfileDir, shortcut.ProfileDir)) is { } holder)
            return L10n.Format("“{0}” already uses the folder {1}. Give this Claude a folder of its own.", holder.Name.Trim(), shortcut.Folder);
        // Both would write the same .lnk, and the second would open the first's profile.
        var renamed = existing is null || !existing.Name.Trim().Equals(shortcut.Name.Trim(), StringComparison.OrdinalIgnoreCase);
        if (renamed && others.FirstOrDefault(s => s.Name.Trim().Equals(shortcut.Name.Trim(), StringComparison.OrdinalIgnoreCase)) is { } namesake)
            return L10n.Format("Another Claude is already called “{0}”. Give this one another name.", namesake.Name.Trim());
        return null;
    }

    /// The colour a shortcut added now is handed: one no other shortcut wears.
    public string NextIconPreset() => IconPreset.Next(Shortcuts.Select(s => s.IconPreset));

    /// The GraftConfig a shortcut launches with — profile plus resolved source.
    public GraftConfig ConfigFor(Shortcut shortcut) => new()
    {
        ShortcutId = shortcut.Id,
        ProfileDir = shortcut.ProfileDir,
        SourceDir = SourceDir(shortcut),
    };

    // MARK: - Editing

    private void EnsureWritable()
    {
        if (LoadError is not null) throw new UnreadableStateException(File, null);
    }

    public void Add(Shortcut shortcut)
    {
        EnsureWritable();
        if (Get(shortcut.Id) is not null) throw new UnreadableStateException(File, null);
        var next = new List<Shortcut>(Shortcuts) { shortcut };
        Write(next);
        Shortcuts = next;
    }

    public void Update(Shortcut shortcut)
    {
        EnsureWritable();
        var next = Shortcuts.ToList();
        var i = next.FindIndex(s => s.Id == shortcut.Id);
        if (i < 0) throw new UnreadableStateException(File, null);
        next[i] = shortcut;
        Write(next);
        Shortcuts = next;
    }

    // A dialog, profile card and account switch can all outlive the object they were drawn from.
    private Shortcut Edit(Guid id, Action<Shortcut> edit)
    {
        lock (_changes)
        {
            var current = Get(id)?.Copy() ?? throw new UnreadableStateException(File, null);
            edit(current);
            Update(current);
            return current;
        }
    }

    public Shortcut SetKeepWarm(Guid id, bool enabled) => Edit(id, s => s.KeepWarm = enabled);

    public Shortcut StopAskingChats(Guid id, string account) => Edit(id, s => s.StopAskingChatsFor = account);

    public void UpdateProfile(Shortcut edited) => Edit(edited.Id, s =>
    {
        if (s.InstalledName is not null) s.InstalledFolder ??= s.Folder;
        s.Name = edited.Name;
        s.Folder = edited.Folder;
        s.Source = edited.Source;
        s.IconPreset = edited.IconPreset;
    });

    public void RecordInstallation(Shortcut installed) => Edit(installed.Id, s =>
    {
        if (s.Name != installed.Name || s.Folder != installed.Folder)
            throw new UnreadableStateException(File, null);
        s.InstalledName = installed.Name;
        s.InstalledFolder = installed.Folder;
    });

    public Shortcut? LastInstallation(Shortcut? row)
    {
        if (row is null || Get(row.Id) is not { } shortcut || shortcut.InstalledName is not string name) return null;
        var folder = shortcut.InstalledFolder ?? shortcut.Folder;
        if (Shortcut.ValidateName(name) is not null || Graft.ValidateFolder(folder) is not null) return null;
        if (Shortcuts.Any(other => other.Id != shortcut.Id
            && (other.Name.Equals(name, StringComparison.OrdinalIgnoreCase)
                || other.InstalledName?.Equals(name, StringComparison.OrdinalIgnoreCase) == true))) return null;
        // A retry must never retarget another profile's copies of a reused folder.
        if (!folder.Equals(shortcut.Folder, StringComparison.OrdinalIgnoreCase)
            && (Shortcuts.Any(s => s.Id != shortcut.Id && s.Folder.Equals(folder, StringComparison.OrdinalIgnoreCase))
                || Fs.Exists(GraftPaths.Profile(folder)))) return null;
        var installed = shortcut.Copy();
        installed.Name = name;
        installed.Folder = folder;
        return installed;
    }

    /// Why a delete must not start at all. Deleting the profile of a Claude that
    /// is open used to remove the shortcut and then refuse the folder, leaving a
    /// login and a history nothing in Graft could reach again.
    public string? DeletionRefusal(Shortcut shortcut, bool deletingProfile, bool isOpen)
    {
        if (!deletingProfile || !isOpen) return null;
        try { if (SharesFolder(shortcut)) return null; }
        catch (IOException) { } // If ownership is unclear, keep the open profile.
        return L10n.Format("“{0}” is still open, so nothing was removed. Quit it, then remove it again.", shortcut.Name.Trim());
    }

    private bool SharesFolder(Shortcut shortcut)
    {
        var profile = WindowsPaths.Resolve(shortcut.ProfileDir);
        return Shortcuts.Any(s => s.Id != shortcut.Id && Fs.SamePath(WindowsPaths.Resolve(s.ProfileDir), profile));
    }

    /// Removes the shortcut. The profile folder — a login and a chat history —
    /// only goes when explicitly asked for, and never while another shortcut
    /// still points at it. Returns a message when the profile could not be
    /// removed. The installer removes the desktop link after this succeeds.
    public string? Delete(Guid id, bool deletingProfile = false) =>
        StateLock.Run(() => SidebarSync.WithAvailableLaunchLock(() => DeleteUnlocked(id, deletingProfile)), TimeSpan.Zero);

    private string? DeleteUnlocked(Guid id, bool deletingProfile)
    {
        EnsureWritable();
        if (Get(id) is not Shortcut shortcut) return null;
        // The confirmation can outlive a change to the folder or another shortcut using it.
        var saved = new ShortcutStore();
        if (saved.LoadError is not null || !Matches(saved.Shortcuts))
            throw new UnreadableStateException(File, null);
        var sharedWithAnother = SharesFolder(shortcut);

        var next = Shortcuts.Where(s => s.Id != id).Select(s =>
        {
            if (s.Source.Kind != SourceKind.Shortcut || s.Source.ShortcutId != id) return s;
            var copy = s.Copy();
            copy.Source = ShortcutSource.Own;
            return copy;
        }).ToList();

        // A locked list must stop the deletion before the profile goes. Keep its
        // original bytes until the folder and its mirror pairs are dealt with.
        var backup = File + "." + Guid.NewGuid().ToString("N") + ".bak";
        Write(next, backup);
        try
        {
            if (!sharedWithAnother)
            {
                if (deletingProfile) Graft.DeleteProfile(shortcut.ProfileDir, ClaudeProcesses.IsRunning);
                else Graft.ForgetMirrors(shortcut.ProfileDir);
            }
        }
        catch
        {
            try { System.IO.File.Move(backup, File, overwrite: true); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                RecoveryError = L10n.Format("Restore {0} as shortcuts.json and reopen Graft before changing profiles.", backup);
                throw new IOException(RecoveryError, e);
            }
            throw;
        }
        Shortcuts = next;
        try { System.IO.File.Delete(backup); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return sharedWithAnother && deletingProfile
            ? L10n.Text("The profile folder was kept: another shortcut still uses it.") : null;
    }

    /// Sources that will not form a loop back to <paramref name="shortcut"/>.
    public List<ShortcutSource> AvailableSources(Shortcut shortcut)
    {
        var options = new List<ShortcutSource> { ShortcutSource.Own, ShortcutSource.Main };
        foreach (var other in Shortcuts.Where(s => s.Id != shortcut.Id))
            if (!LeadsBack(other.Id, shortcut.Id)) options.Add(ShortcutSource.Of(other.Id));
        return options;
    }

    private bool LeadsBack(Guid start, Guid target, int depth = 0)
    {
        if (depth > Shortcuts.Count || Get(start) is not Shortcut node) return false;
        if (node.Source.Kind == SourceKind.Shortcut && node.Source.ShortcutId is Guid next)
            return next == target || LeadsBack(next, target, depth + 1);
        return false;
    }
}
