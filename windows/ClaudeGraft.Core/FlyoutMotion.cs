namespace ClaudeGraft.Core;

/// <summary>
/// A cubic Bezier easing from (0,0) to (1,1), evaluated the way the compositor evaluates the same
/// curve, so a motion can be taken over part-way from where it has reached.
/// </summary>
public readonly record struct CubicBezier(double X1, double Y1, double X2, double Y2)
{
    /// Progress at a fraction of the duration.
    public double At(double time)
    {
        if (time <= 0) return 0;
        if (time >= 1) return 1;
        double lo = 0, hi = 1, s = time;
        for (var i = 0; i < 40; i++)
        {
            var x = Sample(s, X1, X2);
            if (Math.Abs(x - time) < 1e-7) break;
            if (x < time) lo = s; else hi = s;
            s = (lo + hi) / 2;
        }
        return Sample(s, Y1, Y2);
    }

    private static double Sample(double s, double p1, double p2)
    {
        var u = 1 - s;
        return 3 * u * u * s * p1 + 3 * u * s * s * p2 + s * s * s;
    }
}

/// <summary>
/// How the tray flyout moves, as Windows 11's own flyouts do. Distances are along the taskbar's axis in
/// DIPs, positive toward the taskbar, so every edge shares one set of rules.
/// </summary>
public static class FlyoutMotion
{
    public const double OpenMs = 250;
    public const double CloseMs = 167;
    public static readonly CubicBezier OpenCurve = new(0, 0, 0, 1);
    public static readonly CubicBezier CloseCurve = new(1, 0, 1, 1);

    /// The opacity a fade has reached, linear unless given a curve; replayed on the UI thread, which cannot read the compositor's.
    public static double Fade(double from, double to, double elapsedMs, double ms, CubicBezier? curve = null)
    {
        var t = ms <= 0 ? 1 : Math.Clamp(elapsedMs / ms, 0, 1);
        return from + (to - from) * (curve?.At(t) ?? t);
    }

    /// A finger has to travel this far along the axis before a drag is a swipe and not a press.
    public const double SwipeSlop = 10;

    private const double RubberBandPerDip = 0.02;
    private const double CoastSeconds = 0.15;

    /// Where the panel sits for a finger that has moved this far toward the taskbar. Pulled away from it,
    /// past the open position, the panel gives only logarithmically.
    public static double Follow(double toward) =>
        toward >= 0 ? toward : -Math.Log(RubberBandPerDip * -toward + 1);

    /// Whether a release closes the flyout: where it would coast to has passed half its size.
    public static bool ClosesOnRelease(double offset, double velocity, double span) =>
        offset + velocity * CoastSeconds > span / 2;

    /// Whether a drag that has moved this way is a swipe along the axis rather than a scroll across it.
    public static bool BeginsSwipe(double along, double across) =>
        along > SwipeSlop && along > Math.Abs(across);

    /// Whether a scroller at this position still has content to take a drag toward the taskbar.
    /// Dragging toward a bottom or right taskbar pulls the content toward its start; toward a top or left one, its end.
    public static bool ScrollerTakesDrag(double offset, double extent, bool towardStart) =>
        extent > 0.5 && (towardStart ? offset > 0.5 : offset < extent - 0.5);
}
