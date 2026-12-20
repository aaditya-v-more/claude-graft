namespace ClaudeGraft.Core;

public readonly record struct SidebarRows(bool Compact, int Height, int Inset)
{
    public static SidebarRows Normal => new(false, 36, 2);

    public static SidebarRows Fit(double viewport, int rows, int headings, int captions)
    {
        // The ordinary rows and headings take 40 each. A shortcut's second line adds 10.
        var space = (int)Math.Floor(viewport) - 2;
        if (rows <= 0 || space >= 40 * (rows + headings) + 10 * captions) return Normal;

        // Keep a usable target even when a longer list has to scroll.
        var pitch = Math.Clamp(space / rows, 24, 40);
        var inset = Math.Min(2, (pitch - 24) / 2);
        return new(true, pitch - 2 * inset, inset);
    }
}
