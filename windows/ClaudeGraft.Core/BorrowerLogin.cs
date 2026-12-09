using System.Text.Json;

namespace ClaudeGraft.Core;

public sealed record BorrowerAccount(string Id, string? Organization, string? Email, string? OrganizationName)
{
    internal static string? Text(JsonElement obj, string key) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(key, out var value)
        && value.ValueKind == JsonValueKind.String && value.GetString()?.Trim() is { Length: > 0 } text ? text : null;

    public static BorrowerAccount? CommandLine()
    {
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllBytes(GraftPaths.ClaudeConfigFile));
            if (doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("oauthAccount", out var account)
                && Text(account, "accountUuid") is { } id)
                return new(id, Text(account, "organizationUuid"), Text(account, "emailAddress"), Text(account, "organizationName"));
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { }
        return null;
    }
}

internal static class BorrowerLogin
{
    internal sealed record Reading(SharedUsage.Lending State, string? Digest = null, string? Token = null);

    public static Reading ReadCli() => Read(Path.Combine(GraftPaths.ClaudeUserDirectory, ".credentials.json"),
        "claudeAiOauth", "accessToken", "expiresAt", pi: false);

    public static Reading ReadPi(string file) => Read(file, "anthropic", "access", "expires", pi: true);

    private static Reading Read(string file, string entry, string access, string expiration, bool pi)
    {
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllBytes(file));
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return new(SharedUsage.Lending.Unreadable);
            if (!doc.RootElement.TryGetProperty(entry, out var oauth)
                || (pi && BorrowerAccount.Text(oauth, "type") != "oauth")
                || BorrowerAccount.Text(oauth, access) is not { } token) return new(SharedUsage.Lending.SignedOut);
            var expired = oauth.TryGetProperty(expiration, out var date) && date.ValueKind == JsonValueKind.Number
                && date.TryGetDouble(out var time) && time <= DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            return new(expired ? SharedUsage.Lending.Expired : SharedUsage.Lending.Ready, PoolRequest.Digest(token), pi ? token : null);
        }
        catch (IOException e) when (e is FileNotFoundException or DirectoryNotFoundException) { return new(SharedUsage.Lending.SignedOut); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new(SharedUsage.Lending.Unreadable); }
    }
}
