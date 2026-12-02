using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;

namespace ClaudeGraft;

internal sealed class DictationPill : Window
{
    private readonly StackPanel _body = new() { Spacing = 6, Padding = new Thickness(16, 10, 16, 10) };
    private readonly Border _surface = new();
    private readonly TextBlock _state = new() { TextWrapping = TextWrapping.Wrap, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
    private readonly TextBlock _words = new() { TextWrapping = TextWrapping.Wrap };
    private readonly Canvas _level = new() { Height = 18, VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false };
    private readonly List<double> _heard = [];
    private readonly ScrollViewer _scroll;
    private bool _showing;
    private nint _anchor;

    public DictationPill()
    {
        Title = "Claude Graft";
        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsResizable = presenter.IsMaximizable = presenter.IsMinimizable = false;
        presenter.IsAlwaysOnTop = true;
        AppWindow.SetPresenter(presenter);
        AppWindow.IsShownInSwitchers = false;
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        SetWindowLong(hwnd, -20, GetWindowLong(hwnd, -20) | 0x08000080);
        // Rounded by the window itself: a rounded border inside it left the square's corners black.
        _hwnd = hwnd;
        Shape();
        RemoveNonClientFrame();
        var heading = new Grid { ColumnSpacing = 10 };
        heading.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        heading.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        heading.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
        heading.Children.Add(new FontIcon { Glyph = "\uE720", FontSize = 14 });
        heading.Children.Add(_state);
        heading.Children.Add(_level);
        Grid.SetColumn(_state, 1);
        Grid.SetColumn(_level, 2);
        _body.Children.Add(heading);
        _scroll = new ScrollViewer { Content = _words, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden };
        _body.Children.Add(_scroll);
        _surface.Child = _body;
        _surface.IsHitTestVisible = false;
        AutomationProperties.SetAutomationId(_state, "dictation.pill.state");
        AutomationProperties.SetAutomationId(_words, "dictation.pill.transcript");
        AutomationProperties.SetLiveSetting(_state, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        Content = _surface;
        Colors();
        App.SettingsChanged += Colors;
        Closed += (_, _) => App.SettingsChanged -= Colors;
    }

    private readonly nint _hwnd;

    // Showing the window resets its frame, so the shape is set again after each show.
    private void Shape()
    {
        var round = 2;
        DwmSetWindowAttribute(_hwnd, 33, ref round, sizeof(int));
    }

    // The light rim and dark band were the frame a borderless presenter still keeps;
    // as the tray flyout does, the client area is made the whole window.
    private SubclassProc? _subclass;

    private void RemoveNonClientFrame()
    {
        _subclass = (h, msg, w, l, id, data) => msg == 0x0083 && w != 0 ? 0 : DefSubclassProc(h, msg, w, l);
        SetWindowSubclass(_hwnd, _subclass, 1, 0);
    }

    private delegate nint SubclassProc(nint hwnd, uint msg, nint wParam, nint lParam, nuint id, nuint refData);
    [DllImport("comctl32.dll")] private static extern bool SetWindowSubclass(nint hwnd, SubclassProc proc, nuint id, nuint refData);
    [DllImport("comctl32.dll")] private static extern nint DefSubclassProc(nint hwnd, uint msg, nint wParam, nint lParam);

    private void Colors()
    {
        _surface.Background = Themed.Brush("SolidBackgroundFillColorBaseBrush");
        _surface.RequestedTheme = Appearance.ToElementTheme(App.Settings.Theme);
        _state.Foreground = _words.Foreground = Themed.Brush("TextFillColorPrimaryBrush");
    }

    public void Show(nint anchor, string state, string words, double? level)
    {
        _level.Visibility = level is null ? Visibility.Collapsed : Visibility.Visible;
        if (level is { } heard) Listen(Math.Clamp((heard + 60) / 55, 0, 1));
        else StopDrawing();
        if (_showing && anchor == _anchor && _state.Text == state && _words.Text == words) return;
        _anchor = anchor;
        _state.Text = state;
        _words.Text = words;
        _scroll.Visibility = words.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        var id = anchor == 0 ? AppWindow.Id : Win32Interop.GetWindowIdFromWindow(anchor);
        var work = DisplayArea.GetFromWindowId(id, DisplayAreaFallback.Primary).WorkArea;
        var dpi = anchor == 0 ? 0 : GetDpiForWindow(anchor);
        var scale = (dpi == 0 ? 96 : dpi) / 96.0;
        var width = Math.Min(560, (int)(work.Width / scale) - 32);
        _scroll.MaxHeight = Math.Min(415, work.Height / scale * 0.6);
        _surface.Measure(new Windows.Foundation.Size(width, double.PositiveInfinity));
        var w = (int)(width * scale);
        var h = (int)Math.Ceiling(Math.Max(44, _surface.DesiredSize.Height) * scale);
        AppWindow.MoveAndResize(new RectInt32(work.X + (work.Width - w) / 2,
            work.Y + work.Height - h - (int)(22 * scale), w, h));
        if (!_showing)
        {
            _showing = true;
            AppWindow.Show(activateWindow: false);
            Shape();
        }
        _scroll.ChangeView(null, _scroll.ScrollableHeight, null, disableAnimation: true);
    }

    // The voice as bars filling the bar's right side, newest entering at the right edge and
    // fading out leftward so older sound recedes rather than ending at a hard line. Levels
    // arrive with the controller's tick; the bars glide between them at the display's rate.
    private const double BarWidth = 3, BarGap = 2, Pitch = BarWidth + BarGap;
    private DateTime _heardAt, _drawnAt;
    private double _spacing = 40;
    private bool _drawing, _energySaver;

    private void Listen(double loudness)
    {
        var now = DateTime.UtcNow;
        if (_heard.Count > 0) _spacing = Math.Clamp((now - _heardAt).TotalMilliseconds, 15, 120);
        _heardAt = now;
        _heard.Add(loudness);
        var keep = (int)(_level.ActualWidth / Pitch) + 2;
        if (_heard.Count > keep) _heard.RemoveRange(0, _heard.Count - keep);
        if (_drawing) return;
        _drawing = true;
        // Read once per recording, not per frame, as the taskbar strip does.
        _energySaver = TaskbarStrip.EnergySaverOn();
        CompositionTarget.Rendering += Draw;
    }

    private void StopDrawing()
    {
        if (!_drawing) return;
        _drawing = false;
        CompositionTarget.Rendering -= Draw;
        _heard.Clear();
    }

    private void Draw(object? sender, object e)
    {
        var now = DateTime.UtcNow;
        // Energy saver holds it near 60 a second, the taskbar strip's cap.
        if (_energySaver && (now - _drawnAt).TotalMilliseconds < 15) return;
        _drawnAt = now;
        var width = _level.ActualWidth;
        var height = _level.Height;
        _level.Clip = new Microsoft.UI.Xaml.Media.RectangleGeometry { Rect = new(0, 0, width, height) };
        var count = _heard.Count;
        while (_level.Children.Count < count)
            _level.Children.Add(new Microsoft.UI.Xaml.Shapes.Rectangle { Width = BarWidth, RadiusX = 1.5, RadiusY = 1.5 });
        while (_level.Children.Count > count) _level.Children.RemoveAt(_level.Children.Count - 1);
        var glide = Math.Min(1, (now - _heardAt).TotalMilliseconds / _spacing);
        for (var k = 0; k < count; k++)
        {
            var bar = (Microsoft.UI.Xaml.Shapes.Rectangle)_level.Children[k];
            var age = count - 1 - k;
            var x = width - Pitch * (age + glide);
            var tall = Math.Max(3, _heard[k] * height);
            bar.Fill = _state.Foreground;
            bar.Height = tall;
            bar.Opacity = width > 0 ? Math.Pow(Math.Clamp(x / width, 0, 1), 1.6) : 0;
            Canvas.SetLeft(bar, x);
            Canvas.SetTop(bar, (height - tall) / 2);
        }
    }

    public void Hide()
    {
        if (!_showing) return;
        _showing = false;
        _words.Text = "";
        StopDrawing();
        AppWindow.Hide();
    }

    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(nint window, int attribute, ref int value, int size);
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(nint window);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(nint window, int index);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongW")] private static extern int SetWindowLong(nint window, int index, int value);
}
