using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class FlyoutMotionTests
{
    [Fact(DisplayName = "an easing curve starts at nothing and ends at everything")]
    public void CurveEnds()
    {
        foreach (var curve in new[] { FlyoutMotion.OpenCurve, FlyoutMotion.CloseCurve })
        {
            Assert.Equal(0, curve.At(0), 6);
            Assert.Equal(1, curve.At(1), 6);
        }
    }

    [Fact(DisplayName = "the open curve is quick at first and the close curve slow at first")]
    public void CurveShapes()
    {
        Assert.True(FlyoutMotion.OpenCurve.At(0.2) > 0.5);
        Assert.True(FlyoutMotion.CloseCurve.At(0.2) < 0.1);
    }

    [Fact(DisplayName = "a straight-line curve gives back the fraction it is asked about")]
    public void LinearCurve() => Assert.Equal(0.37, new CubicBezier(1 / 3.0, 1 / 3.0, 2 / 3.0, 2 / 3.0).At(0.37), 5);

    [Fact(DisplayName = "an opening fade is linear and has finished by the end of its time")]
    public void FadeIsLinear()
    {
        Assert.Equal(0.25, FlyoutMotion.Fade(0, 1, 25, 100), 6);
        Assert.Equal(1, FlyoutMotion.Fade(0, 1, 400, 100), 6);
    }

    [Fact(DisplayName = "a fade taken over part-way starts from the opacity it has and ends at its target")]
    public void FadeFromPartWay()
    {
        Assert.Equal(0.4, FlyoutMotion.Fade(0.4, 0, 0, 167, FlyoutMotion.CloseCurve), 6);
        Assert.Equal(0, FlyoutMotion.Fade(0.4, 0, 167, 167, FlyoutMotion.CloseCurve), 6);
        Assert.True(FlyoutMotion.Fade(1, 0, 33, 167, FlyoutMotion.CloseCurve) > 0.9);
    }

    [Fact(DisplayName = "dragging toward the taskbar moves the panel exactly as far as the finger")]
    public void FollowsToward() => Assert.Equal(42, FlyoutMotion.Follow(42));

    [Fact(DisplayName = "dragging away from the taskbar gives only a little, and less and less")]
    public void RubberBand()
    {
        var near = FlyoutMotion.Follow(-50);
        var far = FlyoutMotion.Follow(-500);
        Assert.True(near < 0 && far < near);
        Assert.True(far > -10);
        Assert.True((far - near) / 450 > near / 50);
    }

    [Fact(DisplayName = "a release past half the panel's size closes the flyout")]
    public void ClosesPastHalf()
    {
        Assert.True(FlyoutMotion.ClosesOnRelease(210, 0, 400));
        Assert.False(FlyoutMotion.ClosesOnRelease(150, 0, 400));
    }

    [Fact(DisplayName = "a quick flick closes the flyout from near the start and a slow drag does not")]
    public void FlickCloses()
    {
        Assert.True(FlyoutMotion.ClosesOnRelease(20, 1500, 400));
        Assert.False(FlyoutMotion.ClosesOnRelease(20, 100, 400));
    }

    [Fact(DisplayName = "a flick back toward the open position keeps the flyout open even from far down")]
    public void FlickBackStaysOpen() => Assert.False(FlyoutMotion.ClosesOnRelease(180, -2500, 400));

    [Fact(DisplayName = "a drag is a swipe once it has gone past the slop along the axis, more than it has gone across")]
    public void SwipeNeedsAlongTheAxis()
    {
        Assert.True(FlyoutMotion.BeginsSwipe(14, 3));
        Assert.False(FlyoutMotion.BeginsSwipe(6, 0));
        Assert.False(FlyoutMotion.BeginsSwipe(14, 20));
        Assert.False(FlyoutMotion.BeginsSwipe(-30, 0));
    }

    [Fact(DisplayName = "a list scrolled to its start takes no drag toward a bottom taskbar, and one part-way down does")]
    public void ScrollerAtStart()
    {
        Assert.False(FlyoutMotion.ScrollerTakesDrag(0, 300, towardStart: true));
        Assert.True(FlyoutMotion.ScrollerTakesDrag(120, 300, towardStart: true));
    }

    [Fact(DisplayName = "a list scrolled to its end takes no drag toward a top taskbar, and a list that does not scroll takes none")]
    public void ScrollerAtEnd()
    {
        Assert.False(FlyoutMotion.ScrollerTakesDrag(300, 300, towardStart: false));
        Assert.True(FlyoutMotion.ScrollerTakesDrag(100, 300, towardStart: false));
        Assert.False(FlyoutMotion.ScrollerTakesDrag(0, 0, towardStart: true));
    }
}
