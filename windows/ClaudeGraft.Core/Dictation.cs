using System.Text.Json;

namespace ClaudeGraft.Core;

public enum DictationEnd { Requested, Limit, Quiet, Microphone, Chord, Escape, Tap, Away, Disabled, Protected }

public sealed class DictationGesture
{
    public const long Tap = 300, DoubleTap = 400;
    private enum Phase { Idle, Pressed, Held, Tapped, Locking, Locked, Spent }
    public enum Action { Begin, Commit, HandsFree, Finish, CancelTap, CancelChord, CancelEscape }
    private Phase _phase;
    private long _at;

    public bool HandsFree => _phase is Phase.Locking or Phase.Locked;
    public bool KeyExpected => _phase is Phase.Pressed or Phase.Held or Phase.Locking or Phase.Spent;

    public IReadOnlyList<Action> Press(long now)
    {
        switch (_phase)
        {
            case Phase.Idle: return Begin(now);
            case Phase.Tapped when now - _at <= DoubleTap:
                _phase = Phase.Locking;
                return [Action.Commit, Action.HandsFree];
            case Phase.Tapped:
                Begin(now);
                return [Action.CancelTap, Action.Begin];
            case Phase.Locked:
                _phase = Phase.Spent;
                return [Action.Finish];
            default: return [];
        }
    }

    private IReadOnlyList<Action> Begin(long now)
    {
        _phase = Phase.Pressed;
        _at = now;
        return [Action.Begin];
    }

    public IReadOnlyList<Action> Release(long now)
    {
        switch (_phase)
        {
            case Phase.Pressed when now - _at < Tap:
                _phase = Phase.Tapped;
                _at = now;
                return [];
            case Phase.Pressed:
                _phase = Phase.Idle;
                return [Action.Commit, Action.Finish];
            case Phase.Held:
                _phase = Phase.Idle;
                return [Action.Finish];
            case Phase.Locking:
                _phase = Phase.Locked;
                return [];
            case Phase.Spent:
                _phase = Phase.Idle;
                return [];
            default: return [];
        }
    }

    public IReadOnlyList<Action> Tick(long now)
    {
        if (_phase == Phase.Pressed && now - _at >= Tap)
        {
            _phase = Phase.Held;
            return [Action.Commit];
        }
        if (_phase == Phase.Tapped && now - _at > DoubleTap)
        {
            _phase = Phase.Idle;
            return [Action.CancelTap];
        }
        return [];
    }

    public IReadOnlyList<Action> Other(bool escape)
    {
        switch (_phase)
        {
            case Phase.Pressed:
            case Phase.Held:
            case Phase.Locking when escape:
                _phase = Phase.Spent;
                break;
            case Phase.Tapped:
            case Phase.Locked when escape:
                _phase = Phase.Idle;
                break;
            default: return [];
        }
        return [escape ? Action.CancelEscape : Action.CancelChord];
    }

    public IReadOnlyList<Action> Click() => _phase is Phase.Pressed or Phase.Tapped ? Other(escape: false) : [];

    public void Ended() => _phase = KeyExpected ? Phase.Spent : Phase.Idle;
    public void Reset() => _phase = Phase.Idle;
}

public sealed class DictationTranscript
{
    private string _settled = "", _open = "";
    private bool _corrected;

    public string Spoken
    {
        get
        {
            if (_open.Length == 0) return _settled;
            if (_settled.Length == 0 || (_open.StartsWith(_settled, StringComparison.Ordinal)
                && (_open.Length == _settled.Length || !char.IsLetterOrDigit(_open, _settled.Length)))) return _open;
            return _settled + " " + _open;
        }
    }

    public void Take(DictationWire.Frame frame)
    {
        switch (frame.Kind)
        {
            case DictationWire.Kind.Interim:
                if (_corrected) Settle();
                _open = OneLine(frame.Text ?? "");
                break;
            case DictationWire.Kind.Final:
                var words = OneLine(frame.Text ?? "");
                if (words.Length == 0) break;
                _open = words;
                _corrected = true;
                break;
            case DictationWire.Kind.Endpoint:
                Settle();
                break;
        }
    }

    private void Settle()
    {
        _settled = Spoken;
        _open = "";
        _corrected = false;
    }

    public static string OneLine(string value) =>
        string.Join(" ", value.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));

    public static string Insertion(string words, string? before, bool afterOwn)
    {
        if (words.Length == 0 || ",.;:!?)]}’”…".Contains(words[0])) return words;
        if (before is null) return afterOwn ? " " + words : words;
        if (before.Length == 0 || char.IsWhiteSpace(before[^1]) || "([{“‘«\"'/-_@#$\\".Contains(before[^1])) return words;
        return " " + words;
    }
}

public static class DictationWire
{
    public const string KeepAlive = """{"type":"KeepAlive"}""";
    public const string Close = """{"type":"CloseStream"}""";
    public const int SampleRate = 16000, BacklogBytes = SampleRate * 2 * 15;
    public const long LongestMs = 600_000, QuietMs = 45_000, CountdownMs = 30_000;
    public const double QuietLevel = -50;

    public static Uri Address(string language)
    {
        var code = language.Split('-', '_')[0];
        if (code.Length is < 2 or > 3 || !code.All(char.IsAsciiLetter)) code = "en";
        return new Uri("wss://api.anthropic.com/api/ws/speech_to_text/voice_stream"
            + "?encoding=linear16&sample_rate=16000&channels=1&endpointing_ms=300&utterance_end_ms=1000&forward_interims=typed"
            + "&language=" + code.ToLowerInvariant());
    }

    public enum Kind { Other, Interim, Final, Endpoint, Refused, ServiceError }
    public readonly record struct Frame(Kind Kind, string? Text = null);

    public static Frame Read(ReadOnlyMemory<byte> json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var text = BorrowerAccount.Text(root, "data");
            var type = BorrowerAccount.Text(root, "type");
            return type switch
            {
                "TranscriptInterim" when text is not null => new(Kind.Interim, text),
                "TranscriptText" when text is not null => new(Kind.Final, text),
                "TranscriptEndpoint" => new(Kind.Endpoint),
                "error" or "TranscriptError" => new(Refused(root) ? Kind.Refused : Kind.ServiceError),
                _ => default,
            };
        }
        catch (JsonException) { return default; }
    }

    private static bool Refused(JsonElement root)
    {
        if (BorrowerAccount.Text(root, "error_code") == "account_session_invalid") return true;
        return root.TryGetProperty("error", out var error) && error.ValueKind == JsonValueKind.Object
            && error.TryGetProperty("details", out var details) && BorrowerAccount.Text(details, "error_code") == "account_session_invalid";
    }

    public static double Level(ReadOnlySpan<byte> sound)
    {
        var count = sound.Length / 2;
        if (count == 0) return -120;
        double squares = 0;
        for (var index = 0; index < count * 2; index += 2)
        {
            var sample = System.Buffers.Binary.BinaryPrimitives.ReadInt16LittleEndian(sound[index..]) / 32768.0;
            squares += sample * sample;
        }
        return squares == 0 ? -120 : Math.Max(-120, 10 * Math.Log10(squares / count));
    }
}
