using System.Diagnostics;
using System.Runtime.InteropServices;
using ClaudeGraft.Core;
using Microsoft.UI.Composition;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Windows.Graphics;
using Windows.System;
using WinRT;

namespace ClaudeGraft;

/// The tray flyout, as a window rather than a control. WinUI 3 gives a tray icon
/// no popup of its own, so this is a borderless window shaped and coloured to read
/// as a flyout — mica behind, rounded corners — that slides up from behind the
/// taskbar beside the icon and slides back down to dismiss, the way a menu does.
/// It is built once and reused: showing it again refreshes the list rather than
/// making a new window.
public sealed class FlyoutWindow : Window
{
    private readonly FlyoutView _view = new();
    private bool _shown;
    private bool _hiding;
    private bool _animating, _stopping;
    private int _slideId;
    private Task _slide = Task.CompletedTask;
    private bool _refitPending;
    private PointInt32 _anchor;
    private FlyoutEdge _edge;
    private double _scale = 1;
    private RectInt32 _rect;   // where the window rests, once the slide has settled
    private nint _priorForeground;   // the window to hand focus back to on dismiss

    public FlyoutWindow(Action openManager, Action donate, Action quit)
    {
        Content = _view;
        // What a screen reader announces it as; WinUI's own placeholder otherwise.
        Title = "Claude Graft";
        _view.OpenManagerRequested += openManager;
        _view.QuitRequested += quit;
        _view.DonateRequested += donate;
        _view.DismissRequested += Hide;

        // Borderless, always-on-top, out of the taskbar and the switcher. Not
        // the context-menu presenter it looks like it wants: that one shows
        // without ever activating the window, so it never hears the click that
        // lands elsewhere and never dismisses. A plain overlapped presenter
        // activates when shown, which is what makes losing focus mean something.
        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsResizable = false;
        presenter.IsMaximizable = false;
        presenter.IsMinimizable = false;
        // Deliberately not always-on-top: the taskbar is topmost, so a flyout
        // that is not stays below it in z-order and is hidden by it while it
        // slides in and out from behind — no frame where it draws over the bar,
        // and no need to shuffle the taskbar's own z-order to get there. Brought
        // to the foreground on show, it still sits above ordinary windows.
        presenter.IsAlwaysOnTop = false;
        AppWindow.SetPresenter(presenter);
        AppWindow.IsShownInSwitchers = false;
        SystemBackdrop = new ClearBackdrop();
        ApplyAppearance();
        App.SettingsChanged += ApplyAppearance;
        StyleFrame();
        RemoveNonClientFrame();

        // The list grows after it is shown, as each account's usage arrives and
        // its bars appear. The view is stretched to the window and cannot see its
        // own overflow, so it says when it has changed size and the window refits.
        // Shown, it refits within the window it has; hidden, it is sized now, so the next show needs no resize.
        _view.LayoutChanged += () => { if (_shown) Refit(); else SettleHidden(); };
        // A region applies the moment it is set, but layout reports in passing states the frame never
        // shows, measuring both groupings for one; only the state a frame settles on is applied.
        _view.RegionChanged += () =>
        {
            QueueRegion();
        };

        // Esc dismisses wherever focus sits, so it rides an accelerator rather
        // than a key handler on one focused element.
        var esc = new Microsoft.UI.Xaml.Input.KeyboardAccelerator { Key = VirtualKey.Escape };
        esc.Invoked += (_, e) => { e.Handled = true; Hide(); };
        _view.KeyboardAccelerators.Add(esc);
        // Otherwise WinUI shows the accelerator's key — "Esc" — as a tooltip on
        // hover anywhere over the view.
        _view.KeyboardAcceleratorPlacementMode = Microsoft.UI.Xaml.Input.KeyboardAcceleratorPlacementMode.Hidden;

        // Alt+F4 dismisses the flyout too; its next opening reuses this window.
        AppWindow.Closing += DismissOnClose;

        // Losing focus is the light-dismiss: a click anywhere else takes it away.
        Activated += (_, e) =>
        {
            if (e.WindowActivationState == WindowActivationState.Deactivated) Hide(clickedAway: true);
        };
    }

    private void DismissOnClose(AppWindow sender, AppWindowClosingEventArgs args)
    {
        args.Cancel = true;
        Hide();
    }

    private bool _centred, _pendingCentred;

    private bool _conversations, _drawnConversations, _awaitingFrame;
    private (PointInt32 Anchor, nint Prior, bool Centred, bool Conversations)? _queued;
    public void Toggle(PointInt32 anchor, nint priorForeground, bool centred = false, bool conversations = false)
    {
        if (_stopping) return;
        if (_awaitingFrame) return;
        // Mid-dismiss, or the other popup's content on screen: the swap waits until the window is hidden.
        if (_hiding || (_shown && _conversations != conversations))
        {
            _queued = (anchor, priorForeground, centred, conversations);
            Hide();
            return;
        }
        _pendingCentred = centred;
        if (_shown) { Hide(); return; }
        _conversations = conversations;
        _view.OpenForUsage = !conversations;
        _view.SetConversationView(conversations);
        Show(anchor, priorForeground);
    }

    /// Lays the flyout out once, off screen, before it is first asked for: templates, both groupings, the
    /// day list and the material are settled then, so the first open only slides, like every later one.
    public void Prewarm()
    {
        var work = DisplayArea.Primary.WorkArea;
        var scale = TrayAnchor.ScaleFor(new PointInt32(work.X + work.Width - 1, work.Y + work.Height - 1));
        _view.FitTo(work.Height / scale - 16);
        _view.Reload();
        // Just below the primary screen, off it but nearest it, so it lays out at that screen's DPI.
        var screen = DisplayArea.Primary.OuterBounds;
        AppWindow.Move(new PointInt32(screen.X + screen.Width / 4, screen.Y + screen.Height + 10));
        AppWindow.Show(activateWindow: false);
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            _view.RemeasureDayList();
            _view.MeasureGroupings();
            if (_shown) return;
            // Sized now too: the first show's resize otherwise puts a frame of the old size on screen.
            _view.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
            AppWindow.Resize(new SizeInt32((int)Math.Ceiling(_view.DesiredSize.Width * scale), (int)Math.Ceiling(_view.DesiredSize.Height * scale)));
            AppWindow.Hide();
            Park();
        });
    }

    private void Show(PointInt32 anchor, nint priorForeground)
    {
        _anchor = anchor;
        _centred = _pendingCentred;
        _shown = true;
        _hiding = false;
        // Whatever held focus before is handed it back on dismiss. Captured at the
        // click, before the shell could take it.
        _priorForeground = priorForeground;
        if (!_conversations) _view.Reload();
        _view.HoldAt(0);
        Refit();   // sets _rect and puts the window at its resting corner
        _placed = true;

        // The whole flyout slides in from behind the taskbar, the way
        // EverythingToolbar does it: the window starts a full height below its
        // rest, so it sits entirely behind the bar, and rises into place. It is
        // not topmost, so the topmost taskbar hides the part still overlapping it
        // and the flyout reads as emerging from the bar rather than sliding over
        // it. The mica rides along because it is the window's own.
        var full = FullOffset(extra: 0);
        AppWindow.Move(new PointInt32(_rect.X + full.X, _rect.Y + full.Y));
        // A hidden window keeps the last frame it drew; after a swap that frame is the other popup's.
        var stale = _drawnConversations != _conversations;
        _drawnConversations = _conversations;
        AppWindow.Show(activateWindow: true);
        _view.HoldAt(_rect.Height / _scale);
        Activate();
        StyleFrame();
        // Its dropdown is only templated once the window is up, which can change the list's height.
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => { if (_shown && (_view.RemeasureDayList() | _view.MeasureGroupings())) Refit(); });
        // A tray click leaves the shell in the foreground, not this process, so
        // the window comes up without focus and would never hear it being lost.
        // Pulling it to the foreground is what arms the click-away dismiss.
        var focused = SetForegroundWindow(WinRT.Interop.WindowNative.GetWindowHandle(this));
        // A click on the taskbar strip was seen to open nothing; this says whether
        // the flyout came up, and with focus, without a debugger on the machine.
        ClaudeGraft.Core.Diagnostics.Note("flyout.shown", new Dictionary<string, object?> { ["centred"] = _centred, ["focused"] = focused });

        // The window is the whole motion; the content rides with it as one piece.
        // Parallaxing the content within the window was tried and dropped: the
        // view fills the window with the mica as its surface, so displacing it
        // relative to the frame bares a strip of empty window on the edge it
        // vacates — and pushing that strip behind the taskbar to hide it flips the
        // content's apparent direction, so it read as the content sliding the
        // opposite way to the flyout.
        void Slide() => SlideWindow(full, PointZero, 250, easeIn: false, onDone: () =>
        {
            // A grow deferred while the slide ran — usage bars arriving — is
            // applied now that the window is at rest.
            if (_refitPending) { _refitPending = false; Refit(); }
            _view.HoldScrollBar(false);
        });
        if (!stale) { Slide(); return; }
        // Held behind the taskbar until the swapped content has drawn.
        _awaitingFrame = true;
        AfterFrames(() => { _awaitingFrame = false; if (_shown && !_hiding) Slide(); });
    }

    /// Two composed frames, or a short wait where WinUI stops ticking a window behind the taskbar.
    private void AfterFrames(Action then)
    {
        var ticks = 0;
        var done = false;
        EventHandler<object>? tick = null;
        var timer = DispatcherQueue.CreateTimer();
        void Finish()
        {
            if (done) return;
            done = true;
            Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= tick;
            timer.Stop();
            then();
        }
        tick = (_, _) => { if (++ticks >= 2) Finish(); };
        Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += tick;
        timer.Interval = TimeSpan.FromMilliseconds(80);
        timer.IsRepeating = false;
        timer.Tick += (_, _) => Finish();
        timer.Start();
    }

    private void Hide() => Hide(clickedAway: false);

    private void Hide(bool clickedAway)
    {
        if (!_shown || _hiding) return;
        _hiding = true;
        ClaudeGraft.Core.Diagnostics.Note("flyout.hidden", new Dictionary<string, object?> { ["clickedAway"] = clickedAway });
        var self = WinRT.Interop.WindowNative.GetWindowHandle(this);
        // The window clicked comes forward and would cover the slide; back on top of the
        // ordinary windows, still under the topmost taskbar, without taking focus back.
        if (clickedAway) SetWindowPos(self, 0, 0, 0, 0, 0, SwpNoMove | SwpNoSize | SwpNoActivate);
        // Dismiss is the reverse: the whole window slides back down behind the
        // taskbar and only then is put away. No fade — the bar swallows it.
        var full = FullOffset(extra: 50);
        SlideWindow(PointZero, full, 250, easeIn: true, onDone: () =>
        {
            _shown = false;
            _view.OpenForUsage = false;
            if (_conversations) _view.SetConversationView(false);
            _hiding = false;
            var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
            // Order matters. First push the window right off every screen, so it is
            // no longer sitting behind the taskbar. Then, while it is still the
            // foreground window, hand focus back to whatever had it before: that is
            // the compose that makes the taskbar's acrylic re-sample — with nothing
            // behind it now — and it clears the shadow the slide left. The
            // thread-attach the handoff needs works only while we still hold the
            // foreground, which is why this comes before Hide, not after.
            AppWindow.Move(new PointInt32(100000, 100000));
            // A click elsewhere already chose where focus goes.
            if (!clickedAway && _priorForeground != 0 && _priorForeground != hwnd)
                ForceForeground(_priorForeground);
            AppWindow.Hide();
            _view.ResetPointerStates();
            SettleHidden();
            if (_queued is { } next)
            {
                _queued = null;
                Toggle(next.Anchor, next.Prior, next.Centred, next.Conversations);
            }
        });
    }

    /// Puts the hidden window back inside the primary screen. Left off every screen it takes the DPI of
    /// whichever one is nearest, and the next show changes it back with one frame drawn at the wrong
    /// scale and place.
    private void Park()
    {
        var work = DisplayArea.Primary.WorkArea;
        AppWindow.Move(new PointInt32(work.X + work.Width - AppWindow.Size.Width, work.Y + work.Height - AppWindow.Size.Height));
    }

    private static readonly PointInt32 PointZero = new(0, 0);

    /// A full window dimension in the taskbar's direction, in physical pixels —
    /// far enough that the window starts, or ends, entirely behind the bar. The
    /// extra clears any last edge on the way out.
    private PointInt32 FullOffset(int extra)
    {
        return _edge switch
        {
            FlyoutEdge.Top => new PointInt32(0, -(_rect.Height + extra)),
            FlyoutEdge.Left => new PointInt32(-(_rect.Width + extra), 0),
            FlyoutEdge.Right => new PointInt32(_rect.Width + extra, 0),
            _ => new PointInt32(0, _rect.Height + extra),   // bottom
        };
    }

    /// Brings a window to the foreground even from a process that no longer owns
    /// the foreground, by briefly attaching to the current foreground thread's
    /// input queue — the standard way past the foreground lock. Ported from
    /// EverythingToolbar's helper of the same name.
    private static void ForceForeground(nint handle)
    {
        if (SetForegroundWindow(handle))
        {
            SetActiveWindow(handle);
            return;
        }

        var foreground = GetForegroundWindow();
        var foregroundThread = GetWindowThreadProcessId(foreground, out _);
        var targetThread = GetWindowThreadProcessId(handle, out _);

        if (foregroundThread != targetThread)
            AttachThreadInput(foregroundThread, targetThread, true);
        try
        {
            SetForegroundWindow(handle);
            SetActiveWindow(handle);
        }
        finally
        {
            if (foregroundThread != targetThread)
                AttachThreadInput(foregroundThread, targetThread, false);
        }
    }

    /// Walks the window from one offset of its resting corner to another over the
    /// given span, a frame at a time, each move synced to the compositor so a
    /// full-height slide does not tear.
    // On its own thread rather than the XAML frame tick: with the desktop or taskbar in
    // front, WinUI stops ticking this window and the slide ran as one frame.
    private void SlideWindow(PointInt32 from, PointInt32 to, int ms, bool easeIn, Action onDone)
    {
        if (_stopping) return;
        _animating = true;
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        var rest = _rect;
        var ui = DispatcherQueue;
        var id = Interlocked.Increment(ref _slideId);
        var previous = _slide;
        _slide = Task.Run(async () =>
        {
            await previous.ConfigureAwait(false);
            var clock = Stopwatch.StartNew();
            double t;
            do
            {
                if (id != Volatile.Read(ref _slideId)) return;
                t = Math.Min(1.0, clock.Elapsed.TotalMilliseconds / Motion.Ms(ms));
                // Power-5 in or out, to match EverythingToolbar's feel.
                var eased = easeIn ? Math.Pow(t, 5) : 1 - Math.Pow(1 - t, 5);
                var dx = (int)Math.Round(from.X + (to.X - from.X) * eased);
                var dy = (int)Math.Round(from.Y + (to.Y - from.Y) * eased);
                SetWindowPos(hwnd, 0, rest.X + dx, rest.Y + dy, 0, 0, SwpNoSize | SwpNoZOrder | SwpNoActivate);
                DwmFlush();
            } while (t < 1.0);
            ui.TryEnqueue(() =>
            {
                if (id != _slideId) return;
                _animating = false;
                onDone();
            });
        });
    }

    /// Sizes the window to the content and tucks it against the taskbar. Held off
    /// while a slide is running, so a late grow does not snap the window out from
    /// under the animation; it is applied when the slide settles instead.
    private void Refit()
    {
        // The scale of the monitor it will open on, not of the window as it sits
        // now: a hidden window keeps the DPI of wherever it last showed, which is
        // what made the placement wander.
        var scale = TrayAnchor.ScaleFor(_anchor);

        var workArea = DisplayArea.GetFromPoint(_anchor, DisplayAreaFallback.Nearest).WorkArea;
        _view.FitTo(workArea.Height / scale - 16);
        _view.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        var pad = (int)Math.Round(FlyoutView.ShadowMargin * scale);
        var size = new SizeInt32(
            (int)Math.Ceiling(_view.DesiredSize.Width * scale),
            (int)Math.Ceiling(_view.DesiredSize.Height * scale));
        if (size.Width <= 2 * pad || size.Height <= 2 * pad) return;

        // The panel is placed as the whole flyout used to be, and the window extends past it by the
        // shadow's margin on every side.
        var at = TrayAnchor.Place(new SizeInt32(size.Width - 2 * pad, size.Height - 2 * pad), _anchor, out _edge, _centred);
        at = new PointInt32(at.X - pad, at.Y - pad);
        _view.TopAnchored = _edge == FlyoutEdge.Top;
        _scale = scale;
        // On screen, a resize puts a frame of the old size up first. While the content itself still fits,
        // the window keeps its size and only the panel's edge moves; a new size waits for the next hide.
        // A slide in flight ends at the rest it started from; changing that rest mid-slide left the window short of it.
        // Content that outgrew the window mid-slide would show a scroll bar until the slide settles and the window grows.
        if (_animating) { _refitPending = true; _view.HoldScrollBar(true); return; }
        if (AppWindow.IsVisible && !_hiding && size.Width == _rect.Width && AppWindow.Size.Height == _rect.Height
            && Math.Ceiling(_view.BodyNeed() * scale) <= _rect.Height)
        {
            _view.HoldAt(_rect.Height / scale);
            QueueRegion();
            return;
        }
        _rect = new RectInt32(at.X, at.Y, size.Width, size.Height);
        // A move to where it already is still repaints the whole window, a visible blink mid-animation.
        if (AppWindow.Position.X != _rect.X || AppWindow.Position.Y != _rect.Y || AppWindow.Size.Width != _rect.Width || AppWindow.Size.Height != _rect.Height)
        {
            AppWindow.MoveAndResize(_rect);
        }
        if (AppWindow.IsVisible) _view.HoldAt(_rect.Height / scale);
        QueueRegion();
    }

    /// Sizes the hidden window for the content as it now stands, so the next show needs no resize.
    private void SettleHidden()
    {
        if (_shown || _stopping || !_placed) return;
        _view.HoldAt(0);
        _view.RemeasureDayList();
        _view.MeasureGroupings();
        Refit();
        Park();
    }
    private bool _placed;

    /// The window is as tall as the flyout with its list open, so the part the list has not opened into is
    /// cut away: not there to click. The cut is a plain rectangle a shadow's margin outside the panel, so
    /// it is never seen; the panel's own corners are drawn, not cut.
    // Each change of region makes DWM recompose the window, seen as a flicker at the cut, so the region
    // only changes when the panel settles: while it moves the whole window takes clicks.
    /// The one way the region changes: once the frame has settled, from the panel's settled edge.
    private void QueueRegion()
    {
        if (_regionQueued) return;
        _regionQueued = true;
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => { _regionQueued = false; ApplyRegion(); });
    }

    private void ApplyRegion()
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        var hidden = _view.IsMoving ? 0 : (int)Math.Round(_view.Hidden * _scale);
        if (hidden <= 0 || _rect.Height <= hidden) hidden = 0;
        var key = (hidden, _edge, _rect.Width, _rect.Height);
        if (key == _region) return;
        _region = key;        // No redraw: the cut lies in the clear margin, and repainting the window for it is what flickers.
        if (hidden == 0) { SetWindowRgn(hwnd, 0, false); return; }
        var top = _edge != FlyoutEdge.Top;
        SetWindowRgn(hwnd, CreateRectRgn(0, top ? hidden : 0, _rect.Width, top ? _rect.Height : _rect.Height - hidden), false);
    }
    private (int, FlyoutEdge, int, int) _region;
    private bool _regionQueued;

    [DllImport("user32.dll")] private static extern int SetWindowRgn(nint hwnd, nint region, [MarshalAs(UnmanagedType.Bool)] bool redraw);
    [DllImport("gdi32.dll")] private static extern nint CreateRectRgn(int l, int t, int r, int b);

    // Kept alive as a field: the subclass procedure is called by Windows for the
    // life of the window, and a delegate handed to native code is collected the
    // moment nothing managed references it.
    private SubclassProc? _subclass;

    /// The white rim is the window's non-client frame — outside the client area,
    /// so no content painted over it and no border attribute took it off. Both the
    /// apps that get this right, WPF and Electron, avoid the frame by being truly
    /// transparent windows, which WinUI cannot be. What is left is to remove the
    /// non-client area outright: on WM_NCCALCSIZE the whole window is claimed as
    /// client, so there is no frame band left to paint — the borderless-Win32 move
    /// WPF's WindowChrome makes underneath.
    private void RemoveNonClientFrame()
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        _subclass = (h, msg, w, l, id, data) =>
        {
            if (msg == WM_NCCALCSIZE && w != 0) return 0;   // client area == whole window
            // The class brush paints the redirection surface white; captures that take that surface rather
            // than the composed window (the snipping overlay's frozen frame) showed it. Black is clear there.
            if (msg == WM_ERASEBKGND)
            {
                if (GetClientRect(h, out var area)) FillRect(w, ref area, GetStockObject(BLACK_BRUSH));
                return 1;
            }
            return DefSubclassProc(h, msg, w, l);
        };
        SetWindowSubclass(hwnd, _subclass, 1, 0);
    }

    /// Theme and material from the current settings, applied on build and again whenever they change. The
    /// window itself is clear; the material is an element of the panel, so it can follow the panel's size.
    private BackdropMaterial? _appliedBackdrop;

    private void ApplyAppearance()
    {
        Theming.Refresh(_view, Appearance.ToElementTheme(App.Settings.Theme));
        if (_appliedBackdrop == App.Settings.Backdrop) return;
        var material = App.Settings.Backdrop;
        _view.SetMaterial(() => Appearance.ToBackdrop(material));
        _appliedBackdrop = App.Settings.Backdrop;
    }

    internal async Task PrepareForExitAsync()
    {
        _stopping = true;
        _shown = false;
        Interlocked.Increment(ref _slideId);
        App.SettingsChanged -= ApplyAppearance;
        // A move already sent to this HWND must finish while its dispatcher can still answer.
        try
        {
            await _slide;
            AppWindow.Hide();
        }
        finally
        {
            AppWindow.Closing -= DismissOnClose;
            _view.ReleaseMaterial();
        }
    }

    private void StyleFrame()
    {
        // The window is clear and the panel draws its own corners, border and shadow, so DWM is told to
        // draw none of its own: any it drew would outline the whole window, not the panel.
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        int square = DWMWCP_DONOTROUND;
        DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, ref square, sizeof(int));
        int none = unchecked((int)0xFFFFFFFE);
        DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, ref none, sizeof(int));
        int noMaterial = 1;
        DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, ref noMaterial, sizeof(int));
        // Without these the clear backdrop shows the redirection surface's theme fill, not the desktop.
        var glass = new Margins { Left = -1, Right = -1, Top = -1, Bottom = -1 };
        DwmExtendFrameIntoClientArea(hwnd, ref glass);
        var blur = new BlurBehind { Flags = 3, Enable = 1, Region = CreateRectRgn(0, 0, -1, -1) };
        DwmEnableBlurBehindWindow(hwnd, ref blur);
        DeleteObject(blur.Region);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BlurBehind { public uint Flags; public int Enable; public nint Region; public int TransitionOnMaximized; }

    [StructLayout(LayoutKind.Sequential)]
    private struct Margins { public int Left, Right, Top, Bottom; }

    [DllImport("dwmapi.dll")] private static extern int DwmEnableBlurBehindWindow(nint hwnd, ref BlurBehind blur);
    [DllImport("dwmapi.dll")] private static extern int DwmExtendFrameIntoClientArea(nint hwnd, ref Margins margins);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(nint obj);

    private const int DWMWA_WINDOW_CORNER_PREFERENCE = 33, DWMWA_BORDER_COLOR = 34, DWMWA_SYSTEMBACKDROP_TYPE = 38;
    private const int DWMWCP_DONOTROUND = 1;
    private const uint WM_NCCALCSIZE = 0x0083;

    private delegate nint SubclassProc(nint hwnd, uint msg, nint wParam, nint lParam, nuint id, nuint refData);

    private const uint SwpNoSize = 0x0001, SwpNoMove = 0x0002, SwpNoZOrder = 0x0004, SwpNoActivate = 0x0010;

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(nint hwnd, nint after, int x, int y, int cx, int cy, uint flags);

    [DllImport("comctl32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowSubclass(nint hwnd, SubclassProc proc, nuint id, nuint refData);

    private const uint WM_ERASEBKGND = 0x0014;
    private const int BLACK_BRUSH = 4;

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] private static extern bool GetClientRect(nint hwnd, out Rect rect);
    [DllImport("user32.dll")] private static extern int FillRect(nint dc, ref Rect rect, nint brush);
    [DllImport("gdi32.dll")] private static extern nint GetStockObject(int obj);

    [DllImport("comctl32.dll")]
    private static extern nint DefSubclassProc(nint hwnd, uint msg, nint wParam, nint lParam);

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(nint hwnd, int attribute, ref int value, int size);

    [DllImport("dwmapi.dll")]
    private static extern int DwmFlush();

    [DllImport("user32.dll")]
    private static extern nint GetForegroundWindow();

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetForegroundWindow(nint hwnd);

    [DllImport("user32.dll")]
    private static extern nint SetActiveWindow(nint hwnd);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(nint hwnd, out uint processId);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool AttachThreadInput(uint attachTo, uint attachFrom, [MarshalAs(UnmanagedType.Bool)] bool attach);
}
