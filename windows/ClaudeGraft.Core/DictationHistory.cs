using System.Text.Json;

namespace ClaudeGraft.Core;

public sealed class DictationHistory
{
    public sealed record Entry(Guid Id, DateTimeOffset At, string Words);
    public static IReadOnlyList<int> Sizes { get; } = [0, 10, 50, 200, 1000];
    public static int Capacity(int setting) => Sizes.Contains(setting) ? setting : 0;

    private readonly string _file, _unfinished;
    private readonly List<Entry> _entries;
    private Guid? _draft;
    public IReadOnlyList<Entry> Entries => _entries;

    public DictationHistory(string directory, int capacity)
    {
        _file = Path.Combine(directory, "dictation-history.json");
        _unfinished = Path.Combine(directory, "dictation-unfinished.json");
        _entries = capacity > 0 ? Read<List<Entry>>(_file) ?? [] : [];
        if (capacity > 0 && Read<Entry>(_unfinished) is { } interrupted)
        {
            if (_entries.All(e => e.Id != interrupted.Id)) _entries.Insert(0, interrupted);
            Trim(capacity);
            if (Save()) Delete(_unfinished);
        }
        else if (capacity == 0 || _entries.Count > capacity) Keep(capacity);
    }

    public void Draft(Entry entry, int capacity)
    {
        if (capacity <= 0 || string.IsNullOrWhiteSpace(entry.Words)) return;
        if (Write(_unfinished, entry)) _draft = entry.Id;
    }

    public void Finish(Entry? entry, Guid id, int capacity, bool correctionOnly = false)
    {
        var saved = true;
        if (entry is { Words.Length: > 0 } && capacity > 0)
        {
            var index = _entries.FindIndex(e => e.Id == id);
            // A late correction must respect a removal or a smaller history limit.
            if (index < 0 && correctionOnly) return;
            if (index >= 0) _entries[index] = _entries[index] with { Words = entry.Words };
            else
            {
                _entries.Add(entry);
                _entries.Sort((a, b) => b.At.CompareTo(a.At));
            }
            Trim(capacity);
            saved = Save();
        }
        if (_draft == id && saved) { _draft = null; Delete(_unfinished); }
    }

    public void Remove(Guid id)
    {
        if (_draft == id && Delete(_unfinished)) _draft = null;
        _entries.RemoveAll(e => e.Id == id);
        Save();
    }

    public void Keep(int capacity)
    {
        Trim(capacity);
        if (capacity <= 0) { _draft = null; Delete(_unfinished); }
        Save();
    }

    private void Trim(int capacity)
    {
        capacity = Math.Max(0, capacity);
        if (_entries.Count > capacity) _entries.RemoveRange(capacity, _entries.Count - capacity);
    }

    private bool Save() => _entries.Count == 0 ? Delete(_file) : Write(_file, _entries);

    private static bool Delete(string path)
    {
        try { File.Delete(path); return true; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    private static bool Write<T>(string path, T value)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            AtomicWrite.Bytes(path, JsonSerializer.SerializeToUtf8Bytes(value));
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    private static T? Read<T>(string path)
    {
        try { return JsonSerializer.Deserialize<T>(File.ReadAllBytes(path)); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return default; }
    }
}
