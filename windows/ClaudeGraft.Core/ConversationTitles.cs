using System.Text.Json;

namespace ClaudeGraft.Core;

public sealed class ConversationTitles
{
    private readonly Dictionary<string, (string Path, long Size, DateTime Written, string? Title)> _files = new();

    // Called on the sharing worker. Publish a fresh snapshot for readers on the UI thread.
    public Dictionary<string, string> Read(string projects, IEnumerable<string> sessions) => ReadPresent(projects, sessions).Titles;

    public (Dictionary<string, string> Titles, HashSet<string> Present) ReadPresent(string projects, IEnumerable<string> sessions)
    {
        var ids = sessions.Where(id => Guid.TryParseExact(id, "D", out _)).ToHashSet();
        foreach (var stale in _files.Keys.Except(ids).ToArray()) _files.Remove(stale);
        var result = new Dictionary<string, string>();
        var present = new HashSet<string>();
        string[]? folders = null;
        foreach (var id in ids)
        {
            try
            {
                _files.TryGetValue(id, out var cached);
                var path = cached.Path;
                if (!File.Exists(path))
                {
                    folders ??= Directory.GetDirectories(projects);
                    path = folders.Select(folder => Path.Combine(folder, id + ".jsonl")).FirstOrDefault(File.Exists);
                }
                if (path is null) continue;
                present.Add(id);
                var file = new FileInfo(path);
                if (path != cached.Path || file.Length != cached.Size || file.LastWriteTimeUtc != cached.Written)
                    _files[id] = cached = (path, file.Length, file.LastWriteTimeUtc, ReadTail(path));
                if (cached.Title is string title) result[id] = title;
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
        return (result, present);
    }

    private static string? ReadTail(string path)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var length = (int)Math.Min(file.Length, 262144);
        file.Position = file.Length - length;
        var bytes = new byte[length];
        file.ReadExactly(bytes);
        string? custom = null, generated = null;
        foreach (var line in System.Text.Encoding.UTF8.GetString(bytes).Split('\n'))
        {
            if (!line.Contains("\"customTitle\"") && !line.Contains("\"aiTitle\"")) continue;
            try
            {
                using var json = JsonDocument.Parse(line);
                if (json.RootElement.ValueKind != JsonValueKind.Object) continue;
                if (Title(json.RootElement, "customTitle") is string chosen) custom = chosen;
                if (Title(json.RootElement, "aiTitle") is string suggested) generated = suggested;
            }
            catch (JsonException) { } // A partial first or last line is normal.
        }
        return custom ?? generated;
    }

    private static string? Title(JsonElement root, string key) =>
        root.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String && value.GetString() is { Length: > 0 } title ? title : null;
}
