using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace ClaudeGraft;

/// A backdrop that paints nothing, so a window shows only what its content draws.
public sealed class ClearBackdrop : SystemBackdrop
{
    // The window backdrop slot takes a system-composition brush, and that compositor needs a system
    // dispatcher queue, which the XAML thread does not have; a thread of its own supplies one.
    private static readonly Lazy<Windows.UI.Composition.CompositionBrush> Clear = new(() =>
    {
        var queue = Windows.System.DispatcherQueueController.CreateOnDedicatedThread();
        using var made = new ManualResetEventSlim();
        Windows.UI.Composition.CompositionBrush? brush = null;
        queue.DispatcherQueue.TryEnqueue(() =>
        {
            brush = new Windows.UI.Composition.Compositor().CreateColorBrush(Windows.UI.Color.FromArgb(0, 0, 0, 0));
            made.Set();
        });
        made.Wait();
        return brush!;
    });

    protected override void OnTargetConnected(ICompositionSupportsSystemBackdrop target, XamlRoot xamlRoot)
    {
        target.SystemBackdrop = Clear.Value;
    }

    protected override void OnTargetDisconnected(ICompositionSupportsSystemBackdrop target)
    {
        target.SystemBackdrop = null;
    }

    // Nothing in a clear backdrop follows the theme or the window's activation.
    protected override void OnDefaultSystemBackdropConfigurationChanged(ICompositionSupportsSystemBackdrop target, XamlRoot xamlRoot)
    {
    }
}
