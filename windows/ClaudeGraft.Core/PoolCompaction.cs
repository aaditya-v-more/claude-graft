using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace ClaudeGraft.Core;

/// <summary>
/// Has Claude Code compact a long conversation before another account answers
/// it, which holds none of its prompt cache and would write it all again at the
/// price of the conversation's own model. Claude Code meets "prompt is too
/// long" by having what it holds summarized and sending the rest again, so the
/// relay says that once, for a move, and has a cheaper model write the summary.
/// </summary>
public static class PoolCompaction
{
    public const string Off = "off", Haiku = "haiku", Sonnet = "sonnet";
    public static readonly string[] Writers = [Off, Haiku, Sonnet];

    /// Null where the conversation moves whole.
    public static string? Model(string? writer) => writer switch { Haiku => "claude-haiku-5-5", Sonnet => "claude-sonnet-5-6", _ => null };

    /// Claude Code reads both numbers and keeps the more of the conversation
    /// word for word the closer they are.
    public const string Refusal = "prompt is too long: 1000001 tokens > 1000000 maximum";

    /// The summary, the latest exchange and the files Claude Code opens again
    /// come to half of this, so compacting anything shorter saves little.
    public const int Worthwhile = 40_000;

    /// What Claude Code says a request is for. A version that does not say is
    /// never asked: one that cannot compact shows the refusal to the person.
    public enum Purpose { Other, Turn, Summary }

    public static Purpose PurposeOf(string? requestClass) => requestClass switch
    {
        "main" => Purpose.Turn,
        "compaction" => Purpose.Summary,
        _ => Purpose.Other,
    };

    /// About how many tokens the messages hold, at the four characters each
    /// that Claude Code counts by. A picture's data and a signature are not text.
    public static int Length(byte[] body)
    {
        static int Text(JsonElement value)
        {
            try { return value.GetString()!.Length; }
            // Half of a surrogate pair is valid JSON that .NET will not decode.
            catch (InvalidOperationException) { return value.GetRawText().Length - 2; }
        }
        static long Characters(JsonElement value) => value.ValueKind switch
        {
            JsonValueKind.String => Text(value),
            JsonValueKind.Array => value.EnumerateArray().Sum(Characters),
            JsonValueKind.Object => value.EnumerateObject()
                .Sum(p => p.NameEquals("data") || p.NameEquals("signature") ? 0 : Characters(p.Value)),
            _ => 0,
        };
        try
        {
            using var doc = JsonDocument.Parse(body);
            return doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("messages", out var messages)
                ? (int)(Characters(messages) / 4) : 0;
        }
        catch (JsonException) { return 0; }
    }

    /// Claude Code's own request for a summary, for another model to answer.
    /// Left out is what belongs to the model it was written for, and the cache
    /// marks, since nothing reads this prompt again.
    public static byte[]? SummaryRequest(byte[] body, string model)
    {
        try
        {
            using var doc = JsonDocument.Parse(body);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return null;
            using var stream = new MemoryStream(body.Length);
            using (var json = new Utf8JsonWriter(stream, new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping }))
            {
                json.WriteStartObject();
                json.WriteString("model", model);
                foreach (var field in doc.RootElement.EnumerateObject())
                {
                    if (field.Name is "model" or "fallbacks" or "speed" or "cache_control") continue;
                    json.WritePropertyName(field.Name);
                    if (field.Name == "output_config" && field.Value.ValueKind == JsonValueKind.Object) WriteEffort(json, field.Value);
                    else WriteUnmarked(json, field.Value);
                }
                json.WriteEndObject();
            }
            return stream.ToArray();
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or ArgumentException) { return null; }
    }

    private static void WriteEffort(Utf8JsonWriter json, JsonElement output)
    {
        json.WriteStartObject();
        foreach (var field in output.EnumerateObject())
            if (field.NameEquals("effort")) json.WriteString("effort", "medium");
            else field.WriteTo(json);
        json.WriteEndObject();
    }

    private static void WriteUnmarked(Utf8JsonWriter json, JsonElement value)
    {
        if (value.ValueKind == JsonValueKind.Array)
        {
            json.WriteStartArray();
            foreach (var item in value.EnumerateArray()) WriteUnmarked(json, item);
            json.WriteEndArray();
        }
        else if (value.ValueKind == JsonValueKind.Object)
        {
            json.WriteStartObject();
            foreach (var field in value.EnumerateObject())
            {
                if (field.NameEquals("cache_control")) continue;
                // What a tool was called with is the conversation's own.
                if (field.NameEquals("input") || field.NameEquals("input_schema")) field.WriteTo(json);
                else
                {
                    json.WritePropertyName(field.Name);
                    WriteUnmarked(json, field.Value);
                }
            }
            json.WriteEndObject();
        }
        else value.WriteTo(json);
    }

    /// Redirected by the test suite, like the config file beside it.
    public static string? SettingsFileOverride { get; set; }

    /// Whether Claude Code compacts by itself, as its settings say; with that
    /// off it shows the refusal instead. The settings file wins over the older
    /// place, which /config still writes.
    public static bool IsOn()
    {
        static JsonElement Read(string path)
        {
            try
            {
                ReadOnlyMemory<byte> content = File.ReadAllBytes(path);
                // Windows editors may save one, and the parser refuses it.
                if (content.Span.StartsWith(Encoding.UTF8.Preamble)) content = content[Encoding.UTF8.Preamble.Length..];
                using var doc = JsonDocument.Parse(content);
                return doc.RootElement.Clone();
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return default; }
        }
        static JsonElement Field(JsonElement value, string name) =>
            value.ValueKind == JsonValueKind.Object && value.TryGetProperty(name, out var field) ? field : default;
        static bool? Switch(JsonElement value) => Field(value, "autoCompactEnabled").ValueKind switch
        {
            JsonValueKind.True => true, JsonValueKind.False => false, _ => null,
        };

        var settings = Read(SettingsFileOverride ?? CommandLineEnvironment.SettingsFile);
        var environment = Field(settings, "env");
        var stopped = new[] { "DISABLE_COMPACT", "DISABLE_AUTO_COMPACT" }.Select(name => Field(environment, name))
            .Any(v => v.ValueKind != JsonValueKind.Undefined && v.ToString().ToLowerInvariant() is not ("" or "0" or "false" or "no" or "off"));
        return !stopped && (Switch(settings) ?? Switch(Read(GraftPaths.ClaudeConfigFile)) ?? true);
    }
}
