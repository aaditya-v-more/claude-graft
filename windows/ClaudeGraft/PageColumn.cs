using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

// A scroller places its content by the width the content asks for, and a column of stretching
// rows asks for little, so in a wide window a capped column slid off centre. Set on the scroller,
// this sizes its content to the viewport, up to its own MaxWidth. Public, or XAML cannot set it.
public static class PageColumn
{
    public static readonly DependencyProperty FitsProperty = DependencyProperty.RegisterAttached(
        "Fits", typeof(bool), typeof(PageColumn), new PropertyMetadata(false, (target, e) =>
        {
            if (target is ScrollViewer scroller && e.NewValue is true) scroller.SizeChanged += Fit;
        }));

    public static bool GetFits(DependencyObject target) => (bool)target.GetValue(FitsProperty);
    public static void SetFits(DependencyObject target, bool value) => target.SetValue(FitsProperty, value);

    private static void Fit(object sender, SizeChangedEventArgs e)
    {
        if (sender is not ScrollViewer { Content: FrameworkElement column } scroller) return;
        var width = Math.Floor(Math.Min(column.MaxWidth, e.NewSize.Width));
        if (Math.Abs(column.Width - width) < 1) return;
        scroller.DispatcherQueue.TryEnqueue(() => column.Width = width);
    }
}
