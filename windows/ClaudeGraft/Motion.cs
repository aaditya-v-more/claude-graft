using System.Globalization;

namespace ClaudeGraft;

// GRAFT_SLOW_MOTION=5 plays the app's own animations five times slower, to watch them frame by frame.
// WinUI's built-in transitions run on their own clock and are not slowed.
internal static class Motion
{
    private static readonly double Factor =
        double.TryParse(Environment.GetEnvironmentVariable("GRAFT_SLOW_MOTION"), NumberStyles.Float, CultureInfo.InvariantCulture, out var factor) && factor > 0 ? factor : 1;

    public static double Ms(double milliseconds) => milliseconds * Factor;
}
