using System.Buffers;
using System.Text.Json;

namespace ClaudeGraft.Core;

public sealed class PiSessionTitles
{
    private readonly Dictionary<string, Session> _sessions = new(StringComparer.Ordinal);
    private string? _root;

    public Dictionary<string, SharedChats.Record> Read(string root, IEnumerable<string> ids)
    {
        if (_root != root) { _root = root; _sessions.Clear(); }
        var wanted = ids.Where(PiDoor.IsSession).ToHashSet();
        foreach (var stale in _sessions.Keys.Except(wanted).ToArray()) _sessions.Remove(stale);
        var result = new Dictionary<string, SharedChats.Record>();
        Dictionary<string, string>? files = null;
        foreach (var id in wanted)
        {
            if (!_sessions.TryGetValue(id, out var session)) _sessions[id] = session = new();
            if (session.Path is null || !File.Exists(session.Path))
            {
                files ??= Find(root, wanted);
                if (files.TryGetValue(id, out var path))
                {
                    if (path != session.Path)
                        _sessions[id] = session = new() { Path = path };
                }
                else if (session.Path is not null && Missing(session.Path))
                {
                    result[id] = new SharedChats.Record(null, true);
                    continue;
                }
            }
            if (session.Path is not null)
            {
                session.Read();
                result[id] = new SharedChats.Record(session.Name ?? session.FirstMessage, false);
            }
        }
        return result;
    }

    private static bool Missing(string path)
    {
        try { File.GetAttributes(path); return false; }
        catch (IOException e) when (e is FileNotFoundException or DirectoryNotFoundException) { return true; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    private static Dictionary<string, string> Find(string root, HashSet<string> wanted)
    {
        var files = new Dictionary<string, string>();
        try
        {
            var options = new EnumerationOptions { IgnoreInaccessible = true };
            foreach (var directory in Directory.EnumerateDirectories(root, "*", options))
            foreach (var file in Directory.EnumerateFiles(directory, "*.jsonl", options))
            {
                var name = Path.GetFileNameWithoutExtension(file);
                var separator = name.LastIndexOf('_');
                if (separator > 0 && wanted.Contains(name[(separator + 1)..]))
                    files.TryAdd(name[(separator + 1)..], file);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return files;
    }

    private sealed class Session
    {
        public string? Path;
        public string? Name, FirstMessage;
        private long _offset, _length;
        private DateTime _written;

        public void Read()
        {
            try
            {
                var info = new FileInfo(Path!);
                var length = info.Length;
                if (length == _length && info.LastWriteTimeUtc == _written) return;
                using var stream = new FileStream(info.FullName, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                if (length < _offset) { _offset = 0; Name = FirstMessage = null; }
                stream.Position = _offset;
                ReadLines(stream, length);
                _written = info.LastWriteTimeUtc;
                _length = length;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }

        private void ReadLines(Stream stream, long length)
        {
            var buffer = ArrayPool<byte>.Shared.Rent(65536);
            try
            {
                using var line = new MemoryStream();
                const int maxLine = 2 * 1024 * 1024;
                var overlong = false;
                while (stream.Position < length)
                {
                    var start = stream.Position;
                    var count = stream.Read(buffer, 0, (int)Math.Min(buffer.Length, length - start));
                    if (count == 0) break;
                    for (var at = 0; at < count;)
                    {
                        var newline = Array.IndexOf(buffer, (byte)'\n', at, count - at);
                        var limit = newline < 0 ? count : newline;
                        overlong |= line.Length + limit - at > maxLine;
                        if (!overlong) line.Write(buffer, at, limit - at);
                        if (newline < 0) break;
                        if (!overlong) ReadEntry(line.GetBuffer().AsMemory(0, (int)line.Length));
                        line.SetLength(0);
                        overlong = false;
                        at = newline + 1;
                        _offset = start + at;
                    }
                }
            }
            finally { ArrayPool<byte>.Shared.Return(buffer); }
        }

        private void ReadEntry(ReadOnlyMemory<byte> line)
        {
            if (line.Span.IndexOf("\"session_info\""u8) < 0
                && (FirstMessage is not null || line.Span.IndexOf("\"user\""u8) < 0)) return;
            try
            {
                using var doc = JsonDocument.Parse(line);
                var root = doc.RootElement;
                var type = BorrowerAccount.Text(root, "type");
                if (type == "session_info") Name = OneLine(BorrowerAccount.Text(root, "name"));
                if (type != "message" || FirstMessage is not null || !root.TryGetProperty("message", out var message)
                    || BorrowerAccount.Text(message, "role") != "user" || !message.TryGetProperty("content", out var content)) return;
                FirstMessage = OneLine(content.ValueKind switch
                {
                    JsonValueKind.String => content.GetString(),
                    JsonValueKind.Array => string.Join(" ", content.EnumerateArray()
                        .Where(block => BorrowerAccount.Text(block, "type") == "text").Select(block => BorrowerAccount.Text(block, "text"))),
                    _ => null,
                });
            }
            catch (JsonException) { }
        }

        private static string? OneLine(string? value)
        {
            if (string.IsNullOrWhiteSpace(value)) return null;
            var text = string.Join(" ", value.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
            return text.Length <= 200 ? text : text[..(char.IsHighSurrogate(text[199]) ? 199 : 200)];
        }
    }
}
