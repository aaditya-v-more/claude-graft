using System.Numerics;
using Microsoft.UI.Composition;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Hosting;

namespace ClaudeGraft;

/// A card glides to wherever layout next puts it, whether a drag, a drop or its menu moved it.
internal static class CardGlide
{
    private const double GlideMs = 250;

    /// Only once the card has been drawn in its first place, or it would fly in from the top of the list.
    public static void Attach(FrameworkElement card)
    {
        void Placed(object sender, RoutedEventArgs e)
        {
            card.Loaded -= Placed;
            card.DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () => Start(card));
        }
        card.Loaded += Placed;
    }

    private static void Start(UIElement card)
    {
        if (!new Windows.UI.ViewManagement.UISettings().AnimationsEnabled) return;
        var visual = ElementCompositionPreview.GetElementVisual(card);
        var c = visual.Compositor;
        var glide = c.CreateVector3KeyFrameAnimation();
        // XAML writes Offset on every arrange, and here that write is what starts the glide.
        glide.Target = "Offset";
        glide.InsertExpressionKeyFrame(1, "this.FinalValue", c.CreateCubicBezierEasingFunction(new Vector2(0.1f, 0.9f), new Vector2(0.2f, 1f)));
        glide.Duration = TimeSpan.FromMilliseconds(Motion.Ms(GlideMs));
        var moves = c.CreateImplicitAnimationCollection();
        moves["Offset"] = glide;
        visual.ImplicitAnimations = moves;
    }
}
