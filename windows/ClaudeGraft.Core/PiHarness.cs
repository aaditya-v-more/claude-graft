using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace ClaudeGraft.Core;

public static class PiHarness
{
    public static string AgentDirectory => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".pi", "agent");
    // Uninstalling leaves ~/.pi behind, so the command is what says Pi is there. PATH is read from
    // the registry because this process's copy predates a Node or Pi installed while Graft runs.
    public static bool Installed => OnPath("pi",
        Environment.GetEnvironmentVariable("Path", EnvironmentVariableTarget.User),
        Environment.GetEnvironmentVariable("Path", EnvironmentVariableTarget.Machine),
        Environment.GetEnvironmentVariable("Path"));

    public static bool OnPath(string command, params string?[] paths)
    {
        var extensions = (Environment.GetEnvironmentVariable("PATHEXT") ?? ".COM;.EXE;.BAT;.CMD")
            .Split(';', StringSplitOptions.RemoveEmptyEntries);
        foreach (var path in paths)
            foreach (var folder in (path ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries))
            {
                string directory;
                try { directory = Environment.ExpandEnvironmentVariables(folder.Trim().Trim('"')); }
                catch (ArgumentException) { continue; }
                if (!Path.IsPathFullyQualified(directory)) continue;
                if (extensions.Any(extension => File.Exists(Path.Combine(directory, command + extension)))) return true;
            }
        return false;
    }
    public const string AuthCommand = "pi install npm:@gotgenes/pi-anthropic-auth";
    private const string AddOnName = "claude-graft.ts";
    private const string Marker = "// Claude Graft for Pi.";
    private const string WindowsControl = "const WINDOWS_CONTROL: WindowsControl | undefined = undefined;";
    private static string ProofFile => Path.Combine(UsagePool.Directory, "pi-probe.key");
    public static bool WasConfigured => File.Exists(ProofFile);

    public enum Route { Off, Waiting, On, NeedsAuth, Unwritable }

    private static JsonElement Settings(string agent)
    {
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(agent, "settings.json")));
            if (doc.RootElement.ValueKind == JsonValueKind.Object) return doc.RootElement.Clone();
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { }
        return default;
    }

    public static bool HasAuth(string agent)
    {
        var settings = Settings(agent);
        if (settings.ValueKind != JsonValueKind.Object || !settings.TryGetProperty("packages", out var packages)
            || packages.ValueKind != JsonValueKind.Array) return false;
        return packages.EnumerateArray().Any(package =>
            (package.ValueKind == JsonValueKind.String ? package.GetString() : BorrowerAccount.Text(package, "source"))
                ?.Contains("gotgenes/pi-anthropic-auth", StringComparison.OrdinalIgnoreCase) == true);
    }

    public static string SessionsDirectory(string? agentDirectory = null)
    {
        var agent = agentDirectory ?? AgentDirectory;
        var set = BorrowerAccount.Text(Settings(agent), "sessionDir");
        if (set is not null)
        {
            if (set.StartsWith("~/") || set.StartsWith("~\\"))
                set = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), set[2..]);
            if (Path.IsPathFullyQualified(set)) return set;
        }
        return Path.Combine(agent, "sessions");
    }

    private static string Extension(string agent) => Path.Combine(agent, "extensions", AddOnName);

    private static string? ReadExtension(string path)
    {
        // The marker in a link's target says nothing about who put the link there.
        if (Fs.IsReparsePoint(path)) throw new IOException("Pi's add-on is a link.");
        try { return File.ReadAllText(path); }
        catch (IOException e) when (e is FileNotFoundException or DirectoryNotFoundException) { return null; }
    }

    public static bool RemoveAddOn(string? agentDirectory = null)
    {
        var path = Extension(agentDirectory ?? AgentDirectory);
        try
        {
            if (ReadExtension(path)?.StartsWith(Marker, StringComparison.Ordinal) != true) return false;
            File.Delete(path);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    public static Route Settle(bool wanted, bool relayReady, string? agentDirectory = null)
    {
        var agent = agentDirectory ?? AgentDirectory;
        if (!wanted)
        {
            RemoveAddOn(agent);
            return Route.Off;
        }
        if (!HasAuth(agent))
        {
            RemoveAddOn(agent);
            return Route.NeedsAuth;
        }
        try
        {
            using var stream = typeof(PiHarness).Assembly.GetManifestResourceStream("ClaudeGraft.Core.PiExtension")
                ?? throw new IOException("Missing Pi extension");
            using var reader = new StreamReader(stream);
            var control = JsonSerializer.Serialize(new { pipe = @"\\.\pipe\" + UsagePool.PipeName, key = Key() });
            var source = reader.ReadToEnd().Replace(WindowsControl, "const WINDOWS_CONTROL: WindowsControl | undefined = " + control + ";");
            var path = Extension(agent);
            var existing = ReadExtension(path);
            if (source != existing)
            {
                if (existing is not null && !existing.StartsWith(Marker, StringComparison.Ordinal)) return Route.Unwritable;
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                AtomicWrite.Bytes(path, Encoding.UTF8.GetBytes(source));
            }
            return relayReady ? Route.On : Route.Waiting;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or FormatException)
        {
            RemoveAddOn(agent);
            return Route.Unwritable;
        }
    }

    private static string Key()
    {
        try { return File.ReadAllText(ProofFile); }
        catch (FileNotFoundException) { }
        catch (DirectoryNotFoundException) { }
        Directory.CreateDirectory(UsagePool.Directory);
        var generated = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
        AtomicWrite.Bytes(ProofFile, Encoding.ASCII.GetBytes(generated));
        return generated;
    }

    public static string? Proof(string? challenge)
    {
        if (challenge is not { Length: 64 } || !challenge.All(char.IsAsciiHexDigit)) return null;
        try
        {
            var key = Convert.FromHexString(File.ReadAllText(ProofFile));
            return key.Length == 32
                ? Convert.ToHexStringLower(HMACSHA256.HashData(key, Encoding.ASCII.GetBytes(challenge))) : null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or FormatException) { return null; }
    }
}
