using System.Runtime.InteropServices;
using ClaudeGraft.Core;

namespace ClaudeGraft;

internal sealed class DictationKeys : IDisposable
{
    public const int RightControl = 0xA3, LeftControl = 0xA2;
    public static readonly int[] Choices = [RightControl, LeftControl, 0x7C, 0x7D, 0x7E, 0x7F, 0x80, 0x81, 0x82];
    public static int Valid(int code) => Choices.Contains(code) ? code : RightControl;
    public static string Label(int code) => code switch
    {
        RightControl => L10n.Text("Right Ctrl"),
        LeftControl => L10n.Text("Left Ctrl"),
        _ => "F" + (Valid(code) - 0x6F),
    };

    internal enum Kind { Press, Release, Chord, Escape, Click, Away }
    internal readonly record struct Input(Kind Kind, long At, nint Foreground);

    private readonly Thread _thread;
    private readonly Action<Input> _receive;
    private readonly TaskCompletionSource<bool> _ready = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly Hook _keyProc, _mouseProc;
    private readonly WindowProc _windowProc;
    private volatile uint _threadId;
    private volatile int _code;
    public int Code { set => _code = Valid(value); }
    public Task<bool> Ready => _ready.Task;

    public DictationKeys(int code, Action<Input> receive)
    {
        Code = code;
        _receive = receive;
        _keyProc = OnKey;
        _mouseProc = OnMouse;
        _windowProc = OnWindow;
        _thread = new Thread(Run) { IsBackground = true, Name = "Dictation keys" };
        _thread.Start();
    }

    private void Run()
    {
        var module = GetModuleHandle(null);
        var window = CreateWindowEx(0x80, "STATIC", "", 0x80000000, 0, 0, 0, 0, 0, 0, module, 0);
        if (window != 0)
        {
            SetWindowSubclass(window, _windowProc, 1, 0);
            WTSRegisterSessionNotification(window, 0);
        }
        _threadId = GetCurrentThreadId();
        var keyboard = SetWindowsHookEx(13, _keyProc, module, 0);
        var mouse = SetWindowsHookEx(14, _mouseProc, module, 0);
        var ok = window != 0 && keyboard != 0 && mouse != 0;
        _ready.SetResult(ok);
        try
        {
            if (ok)
                while (GetMessage(out var message, 0, 0, 0) > 0) DispatchMessage(ref message);
        }
        finally
        {
            _threadId = 0;
            if (keyboard != 0) UnhookWindowsHookEx(keyboard);
            if (mouse != 0) UnhookWindowsHookEx(mouse);
            if (window != 0)
            {
                WTSUnRegisterSessionNotification(window);
                RemoveWindowSubclass(window, _windowProc, 1);
                DestroyWindow(window);
            }
        }
    }

    private void Publish(Kind kind) => _receive(new(kind, Environment.TickCount64, DictationFocus.Foreground()));

    private nint OnKey(int hook, nint message, nint data)
    {
        if (hook >= 0 && (Marshal.ReadInt32(data, 8) & 0x10) == 0)
        {
            var code = Marshal.ReadInt32(data);
            var down = message is 0x100 or 0x104;
            if (code == _code)
            {
                if (down) Publish(ModifiersDown(except: code) ? Kind.Chord : Kind.Press);
                else Publish(Kind.Release);
            }
            else if (down) Publish(code == 0x1B ? Kind.Escape : Kind.Chord);
        }
        return CallNextHookEx(0, hook, message, data);
    }

    private nint OnMouse(int hook, nint message, nint data)
    {
        if (hook >= 0 && message is 0x0201 or 0x0204 or 0x0207 or 0x020B) Publish(Kind.Click);
        return CallNextHookEx(0, hook, message, data);
    }

    private nint OnWindow(nint window, uint message, nint w, nint l, nuint id, nuint reference)
    {
        if ((message == 0x218 && w == 4) || (message == 0x02B1 && w is 2 or 4 or 6 or 7) || (message == 0x11 && w == 0))
            Publish(Kind.Away);
        return DefSubclassProc(window, message, w, l);
    }

    public void Dispose()
    {
        if (_threadId is { } id && id != 0) PostThreadMessage(id, 0x12, 0, 0);
    }

    public static bool IsDown(int key) => GetAsyncKeyState(key) < 0;
    private static readonly int[] Modifiers = [0xA0, 0xA1, LeftControl, RightControl, 0xA4, 0xA5, 0x5B, 0x5C];
    public static bool ModifiersDown(int except = 0) => Modifiers.Any(key => key != except && IsDown(key));

    [StructLayout(LayoutKind.Sequential)]
    private struct Message
    {
        public nint Window;
        public uint Id;
        public nuint WParam;
        public nint LParam;
        public uint Time;
        public int X, Y;
        public uint Private;
    }

    private delegate nint Hook(int code, nint message, nint data);
    private delegate nint WindowProc(nint window, uint message, nint w, nint l, nuint id, nuint reference);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern nint SetWindowsHookEx(int hook, Hook callback, nint module, uint threadId);
    [DllImport("user32.dll")] private static extern nint CallNextHookEx(nint hook, int code, nint w, nint l);
    [DllImport("user32.dll")] private static extern bool UnhookWindowsHookEx(nint hook);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetMessage(out Message message, nint window, uint min, uint max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern nint DispatchMessage(ref Message message);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool PostThreadMessage(uint thread, uint message, nint w, nint l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern nint CreateWindowEx(int ex, string cls, string title, uint style,
        int x, int y, int width, int height, nint parent, nint menu, nint module, nint param);
    [DllImport("user32.dll")] private static extern bool DestroyWindow(nint window);
    [DllImport("comctl32.dll")] private static extern bool SetWindowSubclass(nint window, WindowProc proc, nuint id, nuint reference);
    [DllImport("comctl32.dll")] private static extern bool RemoveWindowSubclass(nint window, WindowProc proc, nuint id);
    [DllImport("comctl32.dll")] private static extern nint DefSubclassProc(nint window, uint message, nint w, nint l);
    [DllImport("wtsapi32.dll")] private static extern bool WTSRegisterSessionNotification(nint window, int flags);
    [DllImport("wtsapi32.dll")] private static extern bool WTSUnRegisterSessionNotification(nint window);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern nint GetModuleHandle(string? name);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
}
