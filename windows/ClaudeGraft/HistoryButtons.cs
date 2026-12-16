using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;

namespace ClaudeGraft;

/// The mouse's side buttons as back and forward, wherever the pointer is in the window.
/// A press XAML never routes (over hosted web content, or a key's Browser Back) reaches the
/// window as WM_APPCOMMAND; a press of both kinds is counted once.
internal sealed class HistoryButtons
{
    private const uint WM_APPCOMMAND = 0x0319;
    private const int BrowserBackward = 1, BrowserForward = 2;

    private delegate nint SubclassProc(nint hWnd, uint msg, nint wParam, nint lParam, nuint id, nuint data);

    private readonly Action _back, _forward;
    private readonly SubclassProc _proc;
    private long _lastPress;

    public HistoryButtons(Window window, UIElement root, Action back, Action forward)
    {
        _back = back;
        _forward = forward;
        // Handled controls (a list, a scroll viewer) would otherwise swallow the press.
        root.AddHandler(UIElement.PointerPressedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler(Pressed), handledEventsToo: true);
        _proc = Handle;
        SetWindowSubclass(WinRT.Interop.WindowNative.GetWindowHandle(window), _proc, 2, 0);
    }

    private void Pressed(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint((UIElement)sender).Properties;
        if (point.IsXButton1Pressed) Go(_back);
        else if (point.IsXButton2Pressed) Go(_forward);
        else return;
        e.Handled = true;
    }

    private void Go(Action step)
    {
        _lastPress = Environment.TickCount64;
        step();
    }

    private nint Handle(nint hWnd, uint msg, nint wParam, nint lParam, nuint id, nuint data)
    {
        if (msg == WM_APPCOMMAND)
        {
            var command = (int)((lParam >> 16) & 0x0FFF);
            if (command is BrowserBackward or BrowserForward)
            {
                if (Environment.TickCount64 - _lastPress > 400) Go(command == BrowserBackward ? _back : _forward);
                return 1;
            }
        }
        return DefSubclassProc(hWnd, msg, wParam, lParam);
    }

    [DllImport("comctl32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowSubclass(nint hWnd, SubclassProc proc, nuint id, nuint data);

    [DllImport("comctl32.dll")]
    private static extern nint DefSubclassProc(nint hWnd, uint msg, nint wParam, nint lParam);
}
