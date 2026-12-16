using Windows.Foundation;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace ClaudeGraft;

/// Two equal columns, or one when narrower than two of MinItemWidth. Lays out every child at once:
/// a virtualizing repeater realized nothing while the flyout was hidden, so its rows filled in late.
public sealed class TwoColumnPanel : Panel
{
    public double MinItemWidth { get; set; } = 140;

    private int Columns(double width) => double.IsInfinity(width) || width >= 2 * MinItemWidth ? 2 : 1;

    protected override Size MeasureOverride(Size available)
    {
        var columns = Columns(available.Width);
        var cell = double.IsInfinity(available.Width) ? double.PositiveInfinity : available.Width / columns;
        double height = 0, row = 0, widest = 0;
        for (var i = 0; i < Children.Count; i++)
        {
            Children[i].Measure(new Size(cell, double.PositiveInfinity));
            row = Math.Max(row, Children[i].DesiredSize.Height);
            widest = Math.Max(widest, Children[i].DesiredSize.Width);
            if (i % columns == columns - 1 || i == Children.Count - 1) { height += row; row = 0; }
        }
        return new Size(double.IsInfinity(available.Width) ? widest * columns : available.Width, height);
    }

    protected override Size ArrangeOverride(Size final)
    {
        var columns = Columns(final.Width);
        var cell = final.Width / columns;
        double y = 0;
        for (var start = 0; start < Children.Count; start += columns)
        {
            double row = 0;
            for (var i = start; i < Math.Min(start + columns, Children.Count); i++) row = Math.Max(row, Children[i].DesiredSize.Height);
            for (var i = start; i < Math.Min(start + columns, Children.Count); i++)
                Children[i].Arrange(new Rect((i - start) * cell, y, cell, row));
            y += row;
        }
        return final;
    }
}
