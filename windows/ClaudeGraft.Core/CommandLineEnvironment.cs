using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace ClaudeGraft.Core;

public static class CommandLineEnvironment
{
    public static string SettingsFile => Path.Combine(GraftPaths.ClaudeUserDirectory, "settings.json");
    private static string JournalFile => Path.Combine(UsagePool.Directory, "command-line.json");

    public enum Route { Off, Waiting, On, Conflict, Unreadable }
    public sealed record State(Route Route, string? Conflict = null);

    private sealed record Lease(bool Holding, DateTimeOffset? RemovedAt);

    private static Lease ReadLease()
    {
        try { return JsonSerializer.Deserialize<Lease>(File.ReadAllBytes(JournalFile)) ?? new(false, null); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return new(false, null); }
    }

    private static void SaveLease(Lease lease)
    {
        Directory.CreateDirectory(UsagePool.Directory);
        AtomicWrite.Bytes(JournalFile, JsonSerializer.SerializeToUtf8Bytes(lease));
    }

    public static bool HasLease => File.Exists(JournalFile);

    public static bool MayBeInUse()
    {
        var lease = ReadLease();
        return lease.Holding || (lease.RemovedAt is { } at && CodeProcess.StartedBefore(at));
    }

    public static State Settle(bool wanted, bool relayReady, string? settingsFile = null)
    {
        if (!wanted && !HasLease) return new(Route.Off);
        try
        {
            return SidebarSync.WithLaunchLock(() =>
            {
                var lease = ReadLease();
                var change = Edit(settingsFile ?? SettingsFile, wanted && relayReady,
                    () =>
                    {
                        if (lease.Holding) return;
                        lease = lease with { Holding = true };
                        SaveLease(lease);
                    });
                if (change is null) return new State(Route.Unreadable);
                var removed = change.Value.Holding ? lease.RemovedAt
                    : lease.Holding || change.Value.HadLines ? DateTimeOffset.UtcNow : lease.RemovedAt;
                if (!change.Value.Holding && removed is { } at && !CodeProcess.StartedBefore(at)) removed = null;
                var next = new Lease(change.Value.Holding, removed);
                if (next != lease) SaveLease(next);
                if (!next.Holding && next.RemovedAt is null && File.Exists(JournalFile)) File.Delete(JournalFile);
                if (!wanted) return new State(Route.Off);
                if (change.Value.Conflict is { } name) return new State(Route.Conflict, name);
                return new State(change.Value.Holding ? Route.On : Route.Waiting);
            });
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
        {
            return new(Route.Unreadable);
        }
    }

    private static byte[]? Read(string path)
    {
        try { return File.ReadAllBytes(path); }
        catch (IOException e) when (e is FileNotFoundException or DirectoryNotFoundException) { return null; }
    }

    private static readonly JsonWriterOptions Layout = new() { Indented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    internal static (bool Holding, bool HadLines, string? Conflict)? Edit(string file, bool putIn, Action beforeAdding)
    {
        var destination = new FileInfo(file).LinkTarget is null ? file
            : File.ResolveLinkTarget(file, returnFinalTarget: true)?.FullName ?? throw new IOException("Could not resolve settings");
        var before = Read(destination);
        ReadOnlyMemory<byte> content = before ?? "{}"u8.ToArray();
        var bom = content.Span.StartsWith(Encoding.UTF8.Preamble);
        using var doc = JsonDocument.Parse(bom ? content[Encoding.UTF8.Preamble.Length..] : content);
        if (doc.RootElement.ValueKind != JsonValueKind.Object) return null;
        var properties = doc.RootElement.EnumerateObject().ToList();
        var environments = properties.Where(p => p.NameEquals("env")).ToList();
        if (environments.Count > 1 || environments.Any(e => e.Value.ValueKind != JsonValueKind.Object)) return null;
        var variables = environments.Count == 0 ? [] : environments[0].Value.EnumerateObject().ToList();
        var lines = PoolEnvironment.Lines;
        bool Ours(JsonProperty p) => p.Value.ValueKind == JsonValueKind.String && ClaudeCodeEnvironment.IsLine(p.Name, p.Value.GetString()!);
        var held = variables.Where(Ours).ToList();
        var kept = variables.Where(p => !Ours(p)).ToList();
        var conflict = lines.Keys.FirstOrDefault(name => kept.Any(p => p.Name.Equals(name, StringComparison.OrdinalIgnoreCase)));
        var install = putIn && conflict is null;
        if (install) beforeAdding();
        if (install && held.Count == lines.Count && lines.Keys.All(name => held.Any(p => p.NameEquals(name)))) return (true, true, null);
        if (!install && held.Count == 0) return (false, false, conflict);

        Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
        var temp = destination + ".graft-" + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = File.Create(temp))
            {
                if (bom) stream.Write(Encoding.UTF8.Preamble);
                using var json = new Utf8JsonWriter(stream, Layout);
                void WriteEnv()
                {
                    if (kept.Count == 0 && !install) return;
                    json.WriteStartObject("env");
                    foreach (var setting in kept) WriteProperty(json, setting);
                    if (install)
                        foreach (var (name, value) in lines) json.WriteString(name, value);
                    json.WriteEndObject();
                }
                json.WriteStartObject();
                foreach (var property in properties)
                {
                    if (property.NameEquals("env")) WriteEnv();
                    else WriteProperty(json, property);
                }
                if (environments.Count == 0) WriteEnv();
                json.WriteEndObject();
                json.Flush();
                if (before is null || before.AsSpan().EndsWith("\n"u8)) stream.WriteByte((byte)'\n');
            }
            var current = Read(destination);
            if ((before is null) != (current is null) || !before.AsSpan().SequenceEqual(current)) return null;
            if (before is null) File.Move(temp, destination);
            else File.Replace(temp, destination, null);
            return (install, held.Count > 0, conflict);
        }
        finally { File.Delete(temp); }
    }

    private static void WriteProperty(Utf8JsonWriter writer, JsonProperty property)
    {
        writer.WritePropertyName(property.Name);
        writer.WriteRawValue(property.Value.GetRawText(), skipInputValidation: true);
    }
}
