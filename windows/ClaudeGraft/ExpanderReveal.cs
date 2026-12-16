using System.Numerics;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;

namespace ClaudeGraft;

/// An expander's rows as Windows Settings opens them, timed off its running animations: the card
/// opens at once, what lies beneath glides to its new place, and the rows pop in from above.
internal static class ExpanderReveal
{
    private const double GlideMs = 340, PopMs = 340, FadeDelayMs = 100, FadeMs = 83, Rise = 50;

    public static void Set(UIElement rows, bool open, Panel list, UIElement owner)
    {
        var below = list.Children.SkipWhile(c => !ReferenceEquals(c, owner)).Skip(1).Where(c => c.Visibility == Visibility.Visible).ToList();
        var was = below.Select(c => Top(c, list)).ToList();
        rows.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        list.UpdateLayout();
        for (var i = 0; i < below.Count; i++) Glide(below[i], was[i] - Top(below[i], list));
        if (open) PopIn(rows);
    }

    private static double Top(UIElement item, UIElement list) => item.TransformToVisual(list).TransformPoint(default).Y;

    private static CubicBezierEasingFunction Ease(Compositor c) => c.CreateCubicBezierEasingFunction(new Vector2(0.1f, 0.9f), new Vector2(0.2f, 1f));

    private static void Glide(UIElement item, double from)
    {
        if (Math.Abs(from) < 1) return;
        ElementCompositionPreview.SetIsTranslationEnabled(item, true);
        var visual = ElementCompositionPreview.GetElementVisual(item);
        visual.StartAnimation("Translation", Slide(visual.Compositor, (float)from, GlideMs));
    }

    private static Vector3KeyFrameAnimation Slide(Compositor c, float from, double ms)
    {
        var slide = c.CreateVector3KeyFrameAnimation();
        slide.InsertKeyFrame(0, new Vector3(0, from, 0));
        slide.InsertKeyFrame(1, Vector3.Zero, Ease(c));
        slide.Duration = TimeSpan.FromMilliseconds(Motion.Ms(ms));
        return slide;
    }

    private static void PopIn(UIElement rows)
    {
        ElementCompositionPreview.SetIsTranslationEnabled(rows, true);
        var visual = ElementCompositionPreview.GetElementVisual(rows);
        visual.Opacity = 0;
        visual.StartAnimation("Translation", Slide(visual.Compositor, (float)-Rise, PopMs));
        var fade = visual.Compositor.CreateScalarKeyFrameAnimation();
        fade.InsertKeyFrame(0, 0);
        fade.InsertKeyFrame((float)(FadeDelayMs / (FadeDelayMs + FadeMs)), 0);
        fade.InsertKeyFrame(1, 1);
        fade.Duration = TimeSpan.FromMilliseconds(Motion.Ms(FadeDelayMs + FadeMs));
        visual.StartAnimation("Opacity", fade);
    }
}
