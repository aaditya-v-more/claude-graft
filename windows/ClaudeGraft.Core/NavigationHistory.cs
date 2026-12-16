namespace ClaudeGraft.Core;

/// A page of the window, and the part of it showing where a page has parts (Settings' categories).
public readonly record struct Place(string Section, string? Detail = null);

/// The places a window has shown, walked by the mouse's back and forward buttons.
public sealed class NavigationHistory
{
    private const int Limit = 64;
    private readonly List<Place> _places = [];
    private int _at = -1;

    public bool CanGoBack => _at > 0;
    public bool CanGoForward => _at >= 0 && _at < _places.Count - 1;

    /// A new place drops whatever lay ahead; showing the place already shown adds nothing.
    public void Visit(Place place)
    {
        if (_at >= 0 && _places[_at] == place) return;
        _places.RemoveRange(_at + 1, _places.Count - _at - 1);
        _places.Add(place);
        if (_places.Count > Limit) _places.RemoveAt(0);
        _at = _places.Count - 1;
    }

    public bool TryBack(out Place place) => TryStep(-1, out place);
    public bool TryForward(out Place place) => TryStep(1, out place);

    private bool TryStep(int by, out Place place)
    {
        var to = _at + by;
        place = default;
        if (to < 0 || to >= _places.Count) return false;
        _at = to;
        place = _places[to];
        return true;
    }
}
