using System.Text;
using System.Text.Json;

namespace ClaudeGraft.Core;

public static class SessionLineage
{
    public static List<string> Parents(string session)
    {
        if (!Guid.TryParseExact(session, "D", out _)) return [];
        try
        {
            foreach (var dir in Directory.EnumerateDirectories(GraftPaths.ClaudeProjects))
            {
                var path = Path.Combine(dir, session + ".jsonl");
                if (!File.Exists(path)) continue;
                using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                var length = stream.Length;
                var tail = Math.Max(length - 4 * 1024 * 1024, 0);
                List<string> Read(long offset, int size)
                {
                    stream.Position = offset;
                    var bytes = new byte[size];
                    var read = stream.ReadAtLeast(bytes, size, throwOnEndOfStream: false);
                    return Parents(session, Encoding.UTF8.GetString(bytes, 0, read));
                }
                var parents = Read(tail, (int)(length - tail));
                return parents.Count == 0 && tail > 0 ? Read(0, 256 * 1024) : parents;
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return [];
    }

    public static List<string> Parents(string session, string transcript)
    {
        foreach (var line in transcript.Split('\n').Reverse())
        {
            if (!line.StartsWith("{\"type\":\"derived-from\"", StringComparison.Ordinal)) continue;
            try
            {
                using var document = JsonDocument.Parse(line);
                var root = document.RootElement;
                if (root.GetProperty("sessionId").GetString() != session) continue;
                return root.GetProperty("sessions").EnumerateArray()
                    .Where(s => s.TryGetProperty("via", out var via) && via.GetString() == "launch" &&
                        s.TryGetProperty("started", out var started) && started.GetString() == session)
                    .Select(s => s.GetProperty("id").GetString()).OfType<string>().Where(id => id != session).Distinct().ToList();
            }
            catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException) { }
        }
        return [];
    }
}
