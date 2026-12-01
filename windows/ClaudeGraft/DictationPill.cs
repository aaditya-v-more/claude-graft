using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Graphics;

namespace ClaudeGraft;

internal sealed class DictationPill : Window
{
    private readonly StackPanel _body = new() { Spacing = 6, Padding = new Thickness(16, 10, 16, 10) };
    private readonly Border _surface = new() { CornerRadius = new CornerRadius(14), BorderThickness = new Thickness(1) };
    private readonly TextBlock _state = new() { TextWrapping = TextWrapping.Wrap, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
    private readonly TextBlock _words = new() { TextWrapping = TextWrapping.Wrap };
    private readonly ProgressBar _level = new() { Width = 54, Height = 4, Minimum = 0, Maximum = 1 };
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
        var heading = new Grid { ColumnSpacing = 10 };
        heading.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        heading.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
        heading.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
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

    private void Colors()
    {
        _surface.Background = Themed.Brush("SolidBackgroundFillColorBaseBrush");
        _surface.BorderBrush = Themed.Brush("DividerStrokeColorDefaultBrush");
        _surface.RequestedTheme = Appearance.ToElementTheme(App.Settings.Theme);
        _state.Foreground = _words.Foreground = Themed.Brush("TextFillColorPrimaryBrush");
    }

    public void Show(nint anchor, string state, string words, double? level)
    {
        _level.Visibility = level is null ? Visibility.Collapsed : Visibility.Visible;
        _level.Value = Math.Clamp(((level ?? -60) + 60) / 55, 0, 1);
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
        }
        _scroll.ChangeView(null, _scroll.ScrollableHeight, null, disableAnimation: true);
    }

    public void Hide()
    {
        if (!_showing) return;
        _showing = false;
        _words.Text = "";
        AppWindow.Hide();
    }

    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(nint window);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(nint window, int index);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongW")] private static extern int SetWindowLong(nint window, int index, int value);
}
