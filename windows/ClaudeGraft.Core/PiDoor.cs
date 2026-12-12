using System.Text.Json;

namespace ClaudeGraft.Core;

public static class PiDoor
{
    public const string Prefix = "/pi/";

    public static (string Session, string Target)? Open(HttpHead head, int port)
    {
        var hosts = head.Fields.Where(field => field.Name.Equals("Host", StringComparison.OrdinalIgnoreCase)).ToArray();
        if (hosts.Length != 1) return null;
        var host = hosts[0].Value;
        if (host != $"127.0.0.1:{port}" && !host.Equals($"localhost:{port}", StringComparison.OrdinalIgnoreCase)) return null;
        if (!head.Target.StartsWith(Prefix, StringComparison.Ordinal)) return null;
        var path = head.Target[Prefix.Length..];
        var slash = path.IndexOf('/');
        if (slash < 0 || !IsSession(path[..slash])) return null;
        var target = path[slash..];
        // Pi enables threads only when its base address names the service.
        const string named = "/" + UsagePool.Host;
        if (target.StartsWith(named + "/", StringComparison.Ordinal)) target = target[named.Length..];
        if (target.StartsWith("//") || target.Any(c => c is '\\' or '#' || char.IsControl(c))) return null;
        return (path[..slash], target);
    }

    public static bool IsSession(string session) =>
        session.Length is >= 1 and <= 64 && session.All(c => char.IsAsciiLetterOrDigit(c) || c == '-');

    public static bool Shaped(ReadOnlyMemory<byte> body)
    {
        try
        {
            using var request = JsonDocument.Parse(body);
            return Shaped(request.RootElement);
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { return false; }
    }

    internal static bool Shaped(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("system", out var system)) return false;
        const string marker = "x-anthropic-billing-header:";
        return system.ValueKind switch
        {
            JsonValueKind.String => system.GetString()?.StartsWith(marker, StringComparison.Ordinal) == true,
            JsonValueKind.Array => system.EnumerateArray().Any(block => BorrowerAccount.Text(block, "type") == "text"
                && BorrowerAccount.Text(block, "text")?.StartsWith(marker, StringComparison.Ordinal) == true),
            _ => false,
        };
    }
}
