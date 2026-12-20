using System.Text.Json.Serialization;

namespace ClaudeGraft.Core;

/// <summary>
/// Describes one grafted Claude Desktop profile: where its data lives, and
/// which other profile — if any — it borrows its Claude Code chats from.
/// </summary>
public sealed class GraftConfig
{
    // A move can complete while Open is waiting for the state or launch lock.
    internal Guid? ShortcutId { get; init; }
    internal bool RequireExistingFolder { get; init; }

    internal bool StillCurrent()
    {
        if (RequireExistingFolder && (!Directory.Exists(ProfileDir) || Fs.IsReparsePoint(ProfileDir))) return false;
        if (ShortcutId is not Guid id) return true;
        var store = new ShortcutStore();
        if (store.Get(id) is not { } current || Graft.ValidateFolder(current.Folder) is not null
            || !Fs.SamePath(current.ProfileDir, ProfileDir) || Fs.IsReparsePoint(ProfileDir)) return false;
        if (current.Source.Kind == SourceKind.Shortcut && (current.Source.ShortcutId is not Guid lender
            || store.Get(lender) is not { } other || Graft.ValidateFolder(other.Folder) is not null)) return false;
        var source = store.SourceDir(current);
        return source is null ? SourceDir is null
            : SourceDir is not null && !Fs.IsReparsePoint(source)
                && Fs.SamePath(source, SourceDir) && !Fs.SamePath(source, ProfileDir);
    }

    /// Absolute path of the --user-data-dir this shortcut launches with.
    [JsonPropertyName("profileDir")]
    public string ProfileDir { get; set; } = "";

    /// Absolute path of the profile to inherit from. null keeps chats separate.
    ///
    /// A profile borrowing another's chats always gets its own copy of them.
    /// Bundles written by earlier versions carry a mirrorChats key saying
    /// whether they wanted one; decoding ignores what it does not know, so an
    /// old bundle migrates the next time its launcher runs and no bundle has to
    /// be rewritten for it to happen.
    [JsonPropertyName("sourceDir")]
    public string? SourceDir { get; set; }
}
