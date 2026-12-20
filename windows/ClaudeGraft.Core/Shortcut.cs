using System.Text.Json.Serialization;

namespace ClaudeGraft.Core;

/// Where a shortcut's Claude Code chats come from.
[JsonConverter(typeof(JsonStringEnumConverter<SourceKind>))]
public enum SourceKind { Own, Main, Shortcut }

public sealed class ShortcutSource
{
    [JsonPropertyName("kind")] public SourceKind Kind { get; set; } = SourceKind.Main;
    /// Set only when Kind is Shortcut.
    [JsonPropertyName("id")] public Guid? ShortcutId { get; set; }

    public static ShortcutSource Own => new() { Kind = SourceKind.Own };
    public static ShortcutSource Main => new() { Kind = SourceKind.Main };
    public static ShortcutSource Of(Guid id) => new() { Kind = SourceKind.Shortcut, ShortcutId = id };

    public bool Equals(ShortcutSource? other) =>
        other is not null && Kind == other.Kind && ShortcutId == other.ShortcutId;
}

/// <summary>
/// One extra Claude Desktop shortcut: a name, a profile folder of its own, and
/// where its Claude Code chats come from.
/// </summary>
public sealed class Shortcut
{
    [JsonPropertyName("id")] public Guid Id { get; set; } = Guid.NewGuid();
    [JsonPropertyName("name")] public string Name { get; set; } = "";
    [JsonPropertyName("folder")] public string Folder { get; set; } = "";
    [JsonPropertyName("source")] public ShortcutSource Source { get; set; } = ShortcutSource.Main;
    /// Absent from an older list reads as Claude's own, so no saved shortcut
    /// changes colour; only a new one is handed a colour.
    [JsonPropertyName("iconPreset")] public string IconPreset { get; set; } = Core.IconPreset.Original;
    /// Name the bundle was last installed under, so a rename can clean up.
    [JsonPropertyName("installedName")] public string? InstalledName { get; set; }
    // A folder move can commit before Windows lets the desktop link be rewritten.
    [JsonPropertyName("installedFolder")] public string? InstalledFolder { get; set; }

    /// Whether the app opens this account's five-hour window on its own when it
    /// finds it closed — the one thing it does off nobody's press. Off unless the
    /// owner turned it on, and absent from an older file reads as off.
    [JsonPropertyName("keepWarm")] public bool KeepWarm { get; set; }

    /// The account whose elsewhere-chats this shortcut has been told to stop
    /// asking about on Open. Keyed by account, since signing into a different one
    /// is a new question; absent from an older file reads as never asked. It
    /// silences the Open prompt, not the offer still shown in the window.
    [JsonPropertyName("stopAskingChatsFor")] public string? StopAskingChatsFor { get; set; }

    [JsonIgnore] public string ProfileDir => GraftPaths.Profile(Folder);

    // A link can reach the desktop before the last save records where it points.
    [JsonIgnore] public bool InstallationPending =>
        InstalledName != Name || (InstalledFolder is not null && InstalledFolder != Folder);

    public static string? ValidateName(string name)
    {
        if (string.IsNullOrWhiteSpace(name)) return L10n.Text("The Claude needs a name.");
        if (name.Trim().Equals("Claude", StringComparison.OrdinalIgnoreCase)
            || name.Trim().Equals("Claude Graft", StringComparison.OrdinalIgnoreCase))
            return L10n.Format("“{0}” is the name of Claude itself. Pick another.", name);
        return Graft.ValidateWindowsName(name.Trim());
    }

    // WScript stores a command line. A folder containing spaces must reach the launcher whole.
    public string LinkArguments() => Folder.Contains(' ') ? $"\"{Folder}\"" : Folder;

    public static string? LinkFolder(string[] arguments, string commandLine)
    {
        if (arguments.Length == 0) return null;
        if (arguments.Length == 1) return arguments[0].Trim();

        // Older links did not quote the folder. Only the original command preserves repeated spaces.
        var command = commandLine.Trim();
        var end = command.StartsWith('"') ? command.IndexOf('"', 1) + 1 : command.IndexOfAny([' ', '\t']);
        if (end <= 0) return null;
        var folder = command[end..].Trim();
        return folder.Split(' ', StringSplitOptions.RemoveEmptyEntries).SequenceEqual(arguments) ? folder : null;
    }

    public bool MatchesLink(string arguments)
    {
        var value = arguments.Trim();
        return value.Equals(Folder, StringComparison.OrdinalIgnoreCase)
            || value.Equals($"\"{Folder}\"", StringComparison.OrdinalIgnoreCase);
    }

    public bool OwnsNamedLink(string arguments, Shortcut? previous) =>
        MatchesLink(arguments) || (previous is not null && previous.Id == Id
            && Name.Equals(previous.Name, StringComparison.OrdinalIgnoreCase) && previous.MatchesLink(arguments));

    /// Everything, so an edit that is cancelled or saved loses nothing it did
    /// not show.
    public Shortcut Copy() => (Shortcut)MemberwiseClone();

    public static Shortcut New(string name, string? folder = null, ShortcutSource? source = null) => new()
    {
        Name = name,
        Folder = folder ?? FolderName(name),
        Source = source ?? ShortcutSource.Main,
    };

    /// "Work Account" -> "Claude-Work-Account", "Claude 2" -> "Claude-2".
    public static string FolderName(string name)
    {
        var words = name.Split(default(char[]), StringSplitOptions.RemoveEmptyEntries)
            .SelectMany(w => new string(w.Select(c => char.IsLetterOrDigit(c) ? c : ' ').ToArray())
                .Split(' ', StringSplitOptions.RemoveEmptyEntries))
            .ToList();
        if (words.Count > 0 && words[0].Equals("claude", StringComparison.OrdinalIgnoreCase))
            words.RemoveAt(0);
        var cleaned = string.Join("-", words);
        return "Claude-" + (cleaned.Length == 0 ? "Profile" : cleaned);
    }
}
