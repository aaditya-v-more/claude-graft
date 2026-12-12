using System.Globalization;
using ClaudeGraft.Core;
using Microsoft.UI.Dispatching;
using Windows.ApplicationModel.DataTransfer;

namespace ClaudeGraft;

internal sealed class DictationController : IDisposable
{
    private readonly DispatcherQueue _ui;
    private readonly DispatcherQueueTimer _clock;
    private DictationKeys? _keys;
    private DictationPill? _pill;
    private readonly DictationGesture _gesture = new();
    private Recording? _record;
    private readonly HashSet<Recording> _putAway = [];
    private Task _microphone = Task.CompletedTask;
    private long _noticeUntil;
    private (nint Window, nint Field, long At)? _lastTyped;
    private bool _disposed;

    public DictationHistory History { get; }
    public bool NeedsMicrophone { get; private set; }
    public bool NeedsKeyboard { get; private set; }
    public event Action? Changed;

    private int Key => DictationKeys.Valid(App.Settings.DictationKey);
    private int Capacity => DictationHistory.Capacity(App.Settings.DictationHistory);
    private static long Now => Environment.TickCount64;

    private sealed class Recording(nint window, long at)
    {
        public Guid Id { get; } = Guid.NewGuid();
        public DateTimeOffset Date { get; } = DateTimeOffset.Now;
        public nint Window { get; } = window;
        public long At { get; } = at;
        public long LastVoice = at, LastSaved = at, LastFocusCheck;
        public double Level = -120;
        public Queue<byte[]> Backlog = new();
        public int BacklogSize;
        public DictationTranscript Transcript = new();
        public CancellationTokenSource MicStop = new();
        public Task<DictationFocus.Place> InitialFocus = Task.FromResult(default(DictationFocus.Place));
        public bool Committed, HandsFree, AudioDone, CheckingFocus, SuppressHistory, Listed;
        public DictationMicrophone.Result AudioResult;
        public DictationEnd? Ending;
        public nint FinishWindow;
        public DictationStream? Stream;
        public DictationHistory.Entry Entry => new(Id, Date, Transcript.Spoken);
    }

    public DictationController(DispatcherQueue ui)
    {
        _ui = ui;
        _clock = ui.CreateTimer();
        _clock.Interval = TimeSpan.FromMilliseconds(40);
        _clock.Tick += (_, _) => Tick();
        History = new DictationHistory(GraftPaths.DictationData, Capacity);
        if (App.Settings.DictationEnabled) _ = Arm();
    }

    public async Task SetEnabled(bool enabled)
    {
        App.Settings.DictationEnabled = enabled;
        App.Settings.Save();
        if (enabled)
        {
            await CheckMicrophone();
            await Arm();
        }
        else
        {
            End(DictationEnd.Disabled);
            _gesture.Reset();
            _keys?.Dispose();
            _keys = null;
            Changed?.Invoke();
        }
    }

    public async Task CheckMicrophone()
    {
        NeedsMicrophone = !await Task.Run(DictationMicrophone.Available);
        if (!_disposed) Changed?.Invoke();
    }

    private async Task Arm()
    {
        if (_disposed || !App.Settings.DictationEnabled || _keys is not null) return;
        DictationKeys? hooks = null;
        hooks = new DictationKeys(Key, input => _ui.TryEnqueue(DispatcherQueuePriority.High, () =>
        {
            if (_keys == hooks && !_disposed) Receive(input);
        }));
        _keys = hooks;
        NeedsKeyboard = !await hooks.Ready;
        if (_keys != hooks) return;
        if (NeedsKeyboard) { _keys.Dispose(); _keys = null; }
        Changed?.Invoke();
    }

    public void SetKey(int code)
    {
        var key = DictationKeys.Valid(code);
        if (key == Key) return;
        End(DictationEnd.Disabled);
        _gesture.Reset();
        App.Settings.DictationKey = key;
        App.Settings.Save();
        if (_keys is not null) _keys.Code = key;
    }

    public void SetHistory(int capacity)
    {
        App.Settings.DictationHistory = DictationHistory.Capacity(capacity);
        App.Settings.Save();
        History.Keep(Capacity);
        if (Capacity == 0) ClearPendingHistory();
        Changed?.Invoke();
    }

    public void ClearHistory()
    {
        History.Keep(0);
        ClearPendingHistory();
        Changed?.Invoke();
    }

    private void ClearPendingHistory()
    {
        if (_record is { } record) record.SuppressHistory = true;
        foreach (var item in _putAway) item.Stream?.Cancel();
        _putAway.Clear();
    }

    private void Receive(DictationKeys.Input input)
    {
        if (input.Kind == DictationKeys.Kind.Away)
        {
            End(DictationEnd.Away);
            _gesture.Reset();
            return;
        }
        if (_record?.Ending is not null && input.Kind == DictationKeys.Kind.Escape)
        {
            End(DictationEnd.Escape);
            return;
        }
        if (_record?.Ending is not null && input.Kind == DictationKeys.Kind.Press) return;
        var actions = input.Kind switch
        {
            DictationKeys.Kind.Press => _gesture.Press(input.At),
            DictationKeys.Kind.Release => _gesture.Release(input.At),
            DictationKeys.Kind.Chord => _gesture.Other(escape: false),
            DictationKeys.Kind.Escape => _gesture.Other(escape: true),
            DictationKeys.Kind.Click => _gesture.Click(),
            _ => [],
        };
        Act(actions, input.At, input.Foreground);
    }

    private void Act(IReadOnlyList<DictationGesture.Action> actions, long at, nint window)
    {
        foreach (var action in actions)
        {
            switch (action)
            {
                case DictationGesture.Action.Begin: Begin(window, at); break;
                case DictationGesture.Action.Commit: Commit(); break;
                case DictationGesture.Action.HandsFree: if (_record is { } record) { record.HandsFree = true; Paint(record); } break;
                case DictationGesture.Action.Finish: End(DictationEnd.Requested, window, fromKey: true); break;
                case DictationGesture.Action.CancelTap: End(DictationEnd.Tap, fromKey: true); break;
                case DictationGesture.Action.CancelChord: End(DictationEnd.Chord, fromKey: true); break;
                case DictationGesture.Action.CancelEscape: End(DictationEnd.Escape, fromKey: true); break;
            }
        }
    }

    private void Begin(nint window, long at)
    {
        if (_record is not null || window == 0) { _gesture.Ended(); return; }
        var record = _record = new Recording(window, at);
        _noticeUntil = 0;
        _pill?.Hide();
        record.InitialFocus = ReadFocus(caret: false);
        _ = CheckInitialFocus(record);
        _microphone = RecordAudio(record, _microphone);
        _clock.Start();
    }

    private async Task RecordAudio(Recording record, Task previous)
    {
        await previous;
        var result = await Task.Run(() => DictationMicrophone.Capture(sound =>
            _ui.TryEnqueue(() => Audio(record, sound)), record.MicStop.Token));
        record.AudioDone = true;
        record.AudioResult = result;
        record.MicStop.Dispose();
        if (_record != record) return;
        if (result == DictationMicrophone.Result.Unavailable)
        {
            NeedsMicrophone = true;
            Changed?.Invoke();
        }
        else if (result == DictationMicrophone.Result.Stopped && NeedsMicrophone)
        {
            NeedsMicrophone = false;
            Changed?.Invoke();
        }
        if (record.Committed && result != DictationMicrophone.Result.Stopped) MicrophoneEnded(record);
        if (record.Ending is not null) record.Stream?.Finish(drain: true);
    }

    private void Audio(Recording record, byte[] sound)
    {
        if (_record != record) return;
        record.Level = DictationWire.Level(sound);
        if (record.Level > DictationWire.QuietLevel) record.LastVoice = Now;
        if (record.Stream is { } stream) stream.Send(sound);
        else
        {
            record.Backlog.Enqueue(sound);
            record.BacklogSize += sound.Length;
            while (record.BacklogSize > DictationWire.BacklogBytes) record.BacklogSize -= record.Backlog.Dequeue().Length;
        }
    }

    private async Task CheckInitialFocus(Recording record)
    {
        var place = await record.InitialFocus;
        if (_record != record) return;
        if (!record.AudioDone && (place.Safety != DictationFocus.Safety.Safe || place.Window != record.Window))
            record.MicStop.Cancel();
    }

    private void Protect(Recording record, bool password)
    {
        if (_record != record) return;
        End(DictationEnd.Protected);
        Notice(record.Window, password ? L10n.Text("A password field has the keyboard. Dictation will work after you leave it.")
            : L10n.Text("Dictation couldn't check which field has the keyboard."));
    }

    private void Commit()
    {
        if (_record is not { } record || record.Committed) return;
        record.Committed = true;
        if (record.InitialFocus.IsCompletedSuccessfully && record.InitialFocus.Result is var focus
            && (focus.Safety != DictationFocus.Safety.Safe || focus.Window != record.Window))
        {
            Protect(record, focus.Safety == DictationFocus.Safety.Protected);
            return;
        }
        if (record.AudioDone && record.AudioResult != DictationMicrophone.Result.Stopped) { MicrophoneEnded(record); return; }
        Paint(record);
        _ = Open(record);
    }

    private async Task Open(Recording record)
    {
        var place = await record.InitialFocus;
        if (_record != record) return;
        if (place.Safety != DictationFocus.Safety.Safe || place.Window != record.Window)
        {
            Protect(record, place.Safety == DictationFocus.Safety.Protected);
            return;
        }
        var profiles = App.Store.Shortcuts.Select(s => s.ProfileDir).Prepend(GraftPaths.DefaultProfile).ToList();
        if (FrontClaude.Profile is { } front) profiles.Insert(0, front);
        var token = await Task.Run(() => FindLogin(profiles));
        if (_record != record) return;
        if (token is null)
        {
            End(DictationEnd.Protected);
            Notice(record.Window, L10n.Text("Open a Claude and sign in to use dictation."));
            return;
        }
        var address = DictationWire.Address(CultureInfo.CurrentUICulture.Name);
        var stream = record.Stream = new DictationStream(token, address, frame => _ui.TryEnqueue(() => Frame(record, frame)));
        foreach (var sound in record.Backlog) stream.Send(sound);
        record.Backlog.Clear();
        if (record.AudioDone && record.Ending is not null) stream.Finish(drain: true);
        var failure = await stream.Run();
        await StreamEnded(record, failure);
    }

    private static string? FindLogin(IEnumerable<string> profiles)
    {
        foreach (var profile in profiles.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            try
            {
                if (ClaudeCredentials.GetToken(profile, (string[])[ClaudeCredentials.InferenceScope]) is { } token) return token.Value;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ClaudeCredentials.CredentialException
                or System.Text.Json.JsonException or InvalidOperationException) { }
        }
        foreach (var account in PoolAccounts.Load())
            if (account.Expires > DateTimeOffset.UtcNow && account.Scopes.Contains(ClaudeCredentials.InferenceScope)
                && PoolAccounts.Unseal(account.Sealed) is { } token) return token;
        return null;
    }

    private void MicrophoneEnded(Recording record)
    {
        if (record.AudioResult == DictationMicrophone.Result.Unavailable || record.Stream is null)
        {
            End(DictationEnd.Protected);
            Notice(record.Window, record.AudioResult == DictationMicrophone.Result.Unavailable
                ? L10n.Text("The microphone couldn't be opened. Check Windows microphone access.")
                : L10n.Text("The microphone went away."));
        }
        else if (record.Ending is null) End(DictationEnd.Microphone);
    }

    private void Frame(Recording record, DictationWire.Frame frame)
    {
        if (_record != record && !_putAway.Contains(record)) return;
        record.Transcript.Take(frame);
        if (_record == record) Paint(record);
    }

    private void End(DictationEnd reason, nint window = 0, bool fromKey = false)
    {
        if (!fromKey) _gesture.Ended();
        if (_record is not { } record) { Hide(); return; }
        if (record.Ending is not null && reason is not (DictationEnd.Escape or DictationEnd.Away or DictationEnd.Disabled or DictationEnd.Protected)) return;
        record.Ending = reason;
        if (!record.AudioDone) record.MicStop.Cancel();
        if (record.Committed && reason is DictationEnd.Requested or DictationEnd.Limit or DictationEnd.Quiet or DictationEnd.Microphone)
        {
            record.FinishWindow = window == 0 ? DictationFocus.Foreground() : window;
            if (record.AudioDone) record.Stream?.Finish(drain: true);
            Paint(record);
            return;
        }
        var keep = record.Committed && !record.SuppressHistory && reason is not (DictationEnd.Escape or DictationEnd.Protected) && Capacity > 0;
        History.Finish(keep ? record.Entry : null, record.Id, Capacity);
        _record = null;
        if (keep && reason == DictationEnd.Chord && record.Stream is { Open: true } stream)
        {
            record.Listed = record.Entry.Words.Length > 0;
            _putAway.Add(record);
            stream.Finish(drain: false);
        }
        else record.Stream?.Cancel();
        record.Backlog.Clear();
        Hide();
        if (keep) Changed?.Invoke();
    }

    private async Task StreamEnded(Recording record, DictationStream.Failure? failure)
    {
        if (_putAway.Remove(record))
        {
            History.Finish(record.Entry, record.Id, Capacity, correctionOnly: record.Listed);
            Changed?.Invoke();
            return;
        }
        if (_record != record) return;
        _gesture.Ended();
        if (!record.AudioDone) record.MicStop.Cancel();
        record.Ending ??= DictationEnd.Requested;
        if (record.FinishWindow == 0) record.FinishWindow = DictationFocus.Foreground();
        var words = record.Transcript.Spoken;
        if (words.Length == 0)
        {
            Complete(record, keep: false);
            Notice(record.Window, FailureText(failure) ?? L10n.Text("Nothing was heard."));
            return;
        }
        Paint(record);
        var until = Now + 1000;
        while ((DictationKeys.IsDown(Key) || DictationKeys.ModifiersDown()) && Now < until && _record == record)
            await Task.Delay(25);
        if (_record != record) return;
        var place = await ReadFocus(caret: true);
        if (_record != record) return;
        if (place.Safety == DictationFocus.Safety.Protected) { Protect(record, password: true); return; }
        if (place.Window == 0) { End(DictationEnd.Away); return; }
        var moved = record.FinishWindow != place.Window;
        var wasLast = _lastTyped is { } last && last.Window == place.Window && last.Field == place.Field && Now - last.At < 45000;
        var typed = !moved && !DictationKeys.IsDown(Key)
            && DictationFocus.Type(DictationTranscript.Insertion(words, place.Before, wasLast), place);
        Complete(record, keep: true);
        if (typed)
        {
            _lastTyped = (place.Window, place.Field, Now);
            if (App.Settings.DictationCopies) Copy(words);
            if (FailureText(failure) is { } trouble) Notice(place.Window, trouble);
            else Hide();
        }
        else
        {
            var copied = Copy(words);
            Notice(place.Window, !copied ? L10n.Text("The words couldn't be typed or copied.")
                : moved ? L10n.Text("You moved to another app, so the words are on the clipboard.")
                : L10n.Text("The words are on the clipboard because they couldn't be typed here."));
        }
    }

    public static bool Copy(string words)
    {
        try
        {
            var package = new DataPackage();
            package.SetText(words);
            Clipboard.SetContent(package);
            return true;
        }
        catch (System.Runtime.InteropServices.COMException) { return false; }
    }

    private void Complete(Recording record, bool keep)
    {
        History.Finish(keep && !record.SuppressHistory ? record.Entry : null, record.Id, Capacity);
        _record = null;
        Changed?.Invoke();
    }

    private static string? FailureText(DictationStream.Failure? failure) => failure switch
    {
        DictationStream.Failure.Unreachable => L10n.Text("Couldn't reach Anthropic for dictation."),
        DictationStream.Failure.Refused => L10n.Text("That login was refused for dictation. Open its Claude once so it can renew it."),
        DictationStream.Failure.Lost => L10n.Text("Dictation lost its connection."),
        DictationStream.Failure.Service => L10n.Text("The dictation service ran into a problem."),
        _ => null,
    };

    private static async Task<DictationFocus.Place> ReadFocus(bool caret)
    {
        try { return await Task.Run(() => DictationFocus.Read(caret)).WaitAsync(TimeSpan.FromMilliseconds(800)); }
        catch (TimeoutException) { return new(DictationFocus.Foreground(), 0, DictationFocus.Safety.Unknown); }
    }

    private async Task MonitorFocus(Recording record)
    {
        record.CheckingFocus = true;
        var place = await ReadFocus(caret: false);
        record.CheckingFocus = false;
        if (_record != record) return;
        if (place.Safety == DictationFocus.Safety.Protected) Protect(record, password: true);
        else if (place.Window == 0) End(DictationEnd.Away);
    }

    private void Tick()
    {
        var now = Now;
        if (_gesture.KeyExpected && !DictationKeys.IsDown(Key))
            Act(_gesture.Release(now), now, DictationFocus.Foreground());
        Act(_gesture.Tick(now), now, DictationFocus.Foreground());
        if (_record is not { } record)
        {
            if (_noticeUntil != 0 && now >= _noticeUntil) Hide();
            if (!_gesture.KeyExpected && _noticeUntil == 0) _clock.Stop();
            return;
        }
        if (record.Committed && !record.CheckingFocus && now - record.LastFocusCheck >= 180)
        {
            record.LastFocusCheck = now;
            _ = MonitorFocus(record);
        }
        if (record.Ending is not null || !record.Committed || _record != record) return;
        if (now - record.At >= DictationWire.LongestMs) { End(DictationEnd.Limit); return; }
        if (record.HandsFree && now - record.LastVoice >= DictationWire.QuietMs) { End(DictationEnd.Quiet); return; }
        if (!record.SuppressHistory && Capacity > 0 && now - record.LastSaved >= 2000)
        {
            record.LastSaved = now;
            History.Draft(record.Entry, Capacity);
        }
        Paint(record);
    }

    private void Paint(Recording record)
    {
        if (!record.Committed || _record != record) return;
        var text = record.Ending is not null ? L10n.Text("Writing it down…") : record.HandsFree
            ? L10n.Format("Listening · press {0} to finish", DictationKeys.Label(Key)) : L10n.Text("Listening…");
        var remaining = DictationWire.LongestMs - (Now - record.At);
        if (record.Ending is null && remaining <= DictationWire.CountdownMs)
            text = L10n.Format("{0} · {1}s left", text, Math.Max(0, (remaining + 999) / 1000));
        (_pill ??= new()).Show(record.Window, text, record.Transcript.Spoken, record.Ending is null ? record.Level : null);
    }

    private void Notice(nint window, string message)
    {
        _noticeUntil = Now + 3500;
        (_pill ??= new()).Show(window, message, "", null);
        _clock.Start();
    }

    private void Hide() { _noticeUntil = 0; _pill?.Hide(); }

    public void Dispose()
    {
        _disposed = true;
        End(DictationEnd.Disabled);
        _keys?.Dispose();
        _keys = null;
        foreach (var record in _putAway) record.Stream?.Cancel();
        _putAway.Clear();
        _clock.Stop();
        _pill?.Close();
    }
}
