using System.Text.Json;

namespace ClaudeGraft.Core;

public sealed record WhatsNew(string? Seen = null, string? Asked = null)
{
    private static string FileName => Path.Combine(GraftPaths.OwnData, "whats-new.json");
    public static string Line(Version version) => $"{version.Major}.{version.Minor}";
    public bool Due(Version version, bool usedBefore) => Line(version) == "2.3" && Seen != "2.3" && (Seen != null || usedBefore);
    public static WhatsNew Load()
    {
        try { return JsonSerializer.Deserialize<WhatsNew>(File.ReadAllBytes(FileName)) ?? new(); }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException) { return new(); }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(GraftPaths.OwnData);
            AtomicWrite.Bytes(FileName, JsonSerializer.SerializeToUtf8Bytes(this));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
