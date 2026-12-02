namespace ClaudeGraft.Core;

/// Watches for transcripts a relay session is waiting for, including a project's first file.
public sealed class TranscriptWatch(Action arrived) : IDisposable
{
    private readonly object _gate = new();
    private FileSystemWatcher? _watcher;
    private HashSet<string> _awaited = [];
    private bool _disposed;

    public void WaitFor(string projects, IEnumerable<string> sessions)
    {
        lock (_gate)
        {
            if (_disposed) return;
            _awaited = sessions.Where(id => Guid.TryParseExact(id, "D", out _)).ToHashSet(StringComparer.OrdinalIgnoreCase);
            var root = Directory.Exists(projects) ? projects : Path.GetDirectoryName(projects);
            if (_awaited.Count == 0 || root is null || !Directory.Exists(root)) root = null;
            if (_watcher?.Path == root) return;
            _watcher?.Dispose();
            _watcher = null;
            if (root is null) return;
            try
            {
                _watcher = new FileSystemWatcher(root, "*.jsonl") { IncludeSubdirectories = true };
                _watcher.Created += Changed;
                _watcher.Changed += Changed;
                _watcher.Renamed += Changed;
                _watcher.EnableRaisingEvents = true;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException)
            {
                _watcher?.Dispose();
                _watcher = null;
            }
        }
    }

    private void Changed(object sender, FileSystemEventArgs e)
    {
        lock (_gate)
        {
            if (sender != _watcher || !_awaited.Contains(Path.GetFileNameWithoutExtension(e.FullPath))) return;
        }
        arrived();
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _disposed = true;
            _watcher?.Dispose();
            _watcher = null;
        }
    }
}
