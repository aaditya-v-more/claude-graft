using ClaudeGraft.Core;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace ClaudeGraft;

/// Swipe toward the taskbar to dismiss, from touch and pen only; a mouse never drags the flyout.
public sealed partial class FlyoutView
{
    internal FlyoutEdge Edge { get; set; } = FlyoutEdge.Bottom;

    public event Action? SwipeStarted;
    /// How far the finger has moved toward the taskbar, in DIPs.
    public event Action<double>? SwipeMoved;
    /// Where the finger left off, toward the taskbar, and how fast it was going that way in DIPs per second.
    public event Action<double, double>? SwipeEnded;

    private bool _armed, _swiping;
    private uint _swipePointer;
    private Windows.Foundation.Point _pressedAt;
    private double _swipeBase, _toward;
    private readonly List<(long Ms, double Toward)> _trail = [];

    // Handled events too: a button under the finger marks its own press handled.
    private void WatchSwipe()
    {
        AddHandler(PointerPressedEvent, new PointerEventHandler(SwipePressed), true);
        AddHandler(PointerMovedEvent, new PointerEventHandler(SwipeMoving), true);
        AddHandler(PointerReleasedEvent, new PointerEventHandler((_, e) => SwipeReleased(e)), true);
        AddHandler(PointerCanceledEvent, new PointerEventHandler((_, e) => SwipeReleased(e)), true);
        AddHandler(PointerCaptureLostEvent, new PointerEventHandler((_, e) => SwipeReleased(e)), true);
    }

    /// Drops a swipe in progress without reporting its end, for a dismissal that came from elsewhere.
    public void CancelSwipe()
    {
        _armed = _swiping = false;
        ReleasePointerCaptures();
    }

    private void SwipePressed(object sender, PointerRoutedEventArgs e)
    {
        if (_swiping || e.Pointer.PointerDeviceType == PointerDeviceType.Mouse) return;
        _swipePointer = e.Pointer.PointerId;
        _pressedAt = e.GetCurrentPoint(null).Position;
        _armed = !ScrollerCanTake(e.OriginalSource as DependencyObject);
        _trail.Clear();
    }

    private void SwipeMoving(object sender, PointerRoutedEventArgs e)
    {
        if (!_armed || e.Pointer.PointerId != _swipePointer) return;
        var at = e.GetCurrentPoint(null).Position;
        var (along, across) = Along(at.X - _pressedAt.X, at.Y - _pressedAt.Y);
        if (!_swiping)
        {
            if (FlyoutMotion.BeginsSwipe(along, across))
            {
                _swiping = true;
                // The drag starts from where the slop ended, so the panel does not jump by it.
                _swipeBase = along;
                CapturePointer(e.Pointer);
                SwipeStarted?.Invoke();
            }
            // Across the axis, or away from the taskbar, it is the list's to scroll.
            else if (along < -FlyoutMotion.SwipeSlop || Math.Abs(across) > FlyoutMotion.SwipeSlop) _armed = false;
            if (!_swiping) return;
        }
        _toward = along - _swipeBase;
        var now = Environment.TickCount64;
        _trail.Add((now, _toward));
        _trail.RemoveAll(s => now - s.Ms > 100);
        SwipeMoved?.Invoke(_toward);
        e.Handled = true;
    }

    private void SwipeReleased(PointerRoutedEventArgs e)
    {
        if (e.Pointer.PointerId != _swipePointer) return;
        var wasSwiping = _swiping;
        _armed = _swiping = false;
        if (!wasSwiping) return;
        ReleasePointerCaptures();
        var speed = 0.0;
        if (_trail.Count > 1 && Environment.TickCount64 - _trail[^1].Ms < 100)
        {
            var span = _trail[^1].Ms - _trail[0].Ms;
            if (span > 0) speed = (_trail[^1].Toward - _trail[0].Toward) / span * 1000;
        }
        SwipeEnded?.Invoke(_toward, speed);
    }

    /// A finger's movement split into how far it went toward the taskbar and how far across.
    private (double Along, double Across) Along(double dx, double dy) => Edge switch
    {
        FlyoutEdge.Top => (-dy, dx),
        FlyoutEdge.Left => (-dx, dy),
        FlyoutEdge.Right => (dx, dy),
        _ => (dy, dx),
    };

    private bool ScrollerCanTake(DependencyObject? from)
    {
        var horizontal = Edge is FlyoutEdge.Left or FlyoutEdge.Right;
        var towardStart = Edge is FlyoutEdge.Bottom or FlyoutEdge.Right;
        for (var node = from; node is not null && node != this; node = VisualTreeHelper.GetParent(node))
        {
            if (node is not ScrollViewer scroller) continue;
            var takes = horizontal
                ? FlyoutMotion.ScrollerTakesDrag(scroller.HorizontalOffset, scroller.ScrollableWidth, towardStart)
                : FlyoutMotion.ScrollerTakesDrag(scroller.VerticalOffset, scroller.ScrollableHeight, towardStart);
            if (takes) return true;
        }
        return false;
    }
}
