using System.Runtime.InteropServices;
using System.Text;

namespace ClaudeGraft;

internal static class DictationFocus
{
    public enum Safety { Unknown, Protected, Safe }
    public readonly record struct Place(nint Window, nint Field, Safety Safety, string? Before = null);

    public static nint Foreground() => GetForegroundWindow();
    [ThreadStatic] private static WindowsAutomation.IUIAutomation? _automation;

    public static Place Read(bool caret)
    {
        var window = Foreground();
        if (window == 0) return default;
        var field = FocusedWindow(window);
        if (NativePassword(field)) return new(window, field, Safety.Protected);
        try
        {
            (_automation ??= WindowsAutomation.Create()).GetFocusedElement(out var element);
            if (element is null) return new(window, field, Safety.Unknown);
            element.GetCurrentPropertyValue(30019, out var password);
            if (password is true) return new(window, field, Safety.Protected);
            if (password is not false) return new(window, field, Safety.Unknown);
            var before = caret ? TextBefore(element) : null;
            return StillHere(window, field) ? new(window, field, Safety.Safe, before) : new(window, field, Safety.Unknown);
        }
        catch (Exception e) when (e is COMException or InvalidCastException)
        {
            return new(window, field, Safety.Unknown);
        }
    }

    private static string? TextBefore(WindowsAutomation.IUIAutomationElement element)
    {
        try
        {
            element.GetCurrentPattern(10024, out var pattern);
            if (pattern is not WindowsAutomation.IUIAutomationTextPattern2 text) return null;
            text.GetCaretRange(out var active, out var range);
            if (!active || range is null) return null;
            range.MoveEndpointByUnit(0, 0, -1, out var moved);
            if (moved == 0) return "";
            range.GetText(32, out var chars);
            return chars;
        }
        catch (COMException) { return null; }
    }

    public static bool StillHere(nint window, nint field) => window != 0 && Foreground() == window && FocusedWindow(window) == field;

    public static bool Type(string words, Place place)
    {
        if (place.Safety != Safety.Safe || !StillHere(place.Window, place.Field) || NativePassword(place.Field)
            || DictationKeys.ModifiersDown()) return false;
        var input = new Input[words.Length * 2];
        for (var i = 0; i < words.Length; i++)
        {
            input[2 * i] = new Input { Type = 1, Keys = new Keyboard { Scan = words[i], Flags = 4 } };
            input[2 * i + 1] = new Input { Type = 1, Keys = new Keyboard { Scan = words[i], Flags = 4 | 2 } };
        }
        return SendInput((uint)input.Length, input, Marshal.SizeOf<Input>()) == input.Length;
    }

    private static nint FocusedWindow(nint window)
    {
        var thread = GetWindowThreadProcessId(window, out _);
        var info = new GuiInfo { Size = Marshal.SizeOf<GuiInfo>() };
        return thread != 0 && GetGUIThreadInfo(thread, ref info) ? info.Focus : 0;
    }

    private static bool NativePassword(nint field)
    {
        if (field == 0) return false;
        var name = new StringBuilder(32);
        GetClassName(field, name, name.Capacity);
        return name.ToString().Equals("Edit", StringComparison.OrdinalIgnoreCase) && (GetWindowLong(field, -16) & 0x20) != 0;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct GuiInfo
    {
        public int Size, Flags;
        public nint Active, Focus, Capture, MenuOwner, MoveSize, Caret;
        public int Left, Top, Right, Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Input
    {
        private uint _type;
        private InputData _data;
        public uint Type { set => _type = value; }
        public Keyboard Keys { set => _data.Keys = value; }
    }
    [StructLayout(LayoutKind.Explicit)]
    private struct InputData
    {
        [FieldOffset(0)] public Keyboard Keys;
        [FieldOffset(0)] public Mouse Mouse;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct Keyboard
    {
        public ushort Key, Scan;
        public uint Flags, Time;
        public nuint Extra;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct Mouse
    {
        public int X, Y;
        public uint Data, Flags, Time;
        public nuint Extra;
    }

    [DllImport("user32.dll")] private static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint window, out uint process);
    [DllImport("user32.dll")] private static extern bool GetGUIThreadInfo(uint thread, ref GuiInfo info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(nint window, StringBuilder name, int max);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(nint window, int index);
    [DllImport("user32.dll")] private static extern uint SendInput(uint count, [In] Input[] input, int size);
}
