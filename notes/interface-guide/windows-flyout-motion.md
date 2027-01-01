# How the Windows flyout moves

[Back to interface.md](../interface.md)

The flyout moves the way Windows 11's Quick Settings does, and the numbers come
from there rather than from taste. Quick Settings keeps its window still and
animates its panel's visual on the compositor. It opens in 250 ms on a cubic
bezier of (0, 0) and (0, 1), and closes in 167 ms on (1, 0) and (1, 1). It
travels a full panel's size toward the taskbar and never fades. With Windows'
animation effects off, it shows and hides at once.

Graft animates `Translation` rather than `Offset`. XAML writes `Offset` on every
arrange, so a late layout pass would snap the panel back in the middle of a
slide. The panel travels one window's size, not the panel's own: the window
carries the shadow margin, and the panel rests short of the bar, so anything
less would leave the panel's edge and shadow showing. The window region cuts at
the work area's edge once, before the first frame, and that cut is what hides
the panel while it is past the bar. Changing the region while the panel moves
flickers.

The earlier slide moved the whole window with `SetWindowPos`, because WinUI
stops ticking a window that sits behind the taskbar. Moving the content inside
the window was tried then and dropped, because the mica belonged to the window
and moving the content bared it. Since the window became clear with a drawn
panel, that objection no longer holds. A compositor animation also keeps
running when the UI thread does not tick. A scoped batch's Completed event ends
each move, with a timer in case it never arrives behind the bar.

The open waits for the first drawn frame before it starts, two composed frames or
a short timer where WinUI does not tick. Started with the show, the clock ran
while the window had not yet presented, and the curve's fastest frames were lost
to a repeated first frame and a 145 px catch-up jump. A hide that arrives during
the wait ends it, so the delayed slide cannot undo the hide.

The panel travels its full size with no fade, as Quick Settings does. A cap of
280 DIPs with a fade was tried, to match Quick Settings' per-frame pace on a panel
about 850 px tall, and dropped: the fade read as foreign to a native flyout. The
opacity animation stays in place for a later need, held at one.

Figures that land while the flyout is open can change its list's height: the
first bars, or a warning line coming or going. The list eases to the new height
over 200 ms by the same path as a change of grouping, and the window grows once,
before the ease. A change that lands during an ease is eased to after it. Until
the relay or a first read answers, a relay account shows its saved figures from
`sharing-history.json`; without them every start opened on "No usage reported
yet" and grew when the read came back.

A touch or pen swipe toward the taskbar follows the finger. Pulled the other
way, it resists along `-ln(k·x + 1)`. On release the flyout closes if its
offset plus its speed times 0.15 s is past half its travel; otherwise it
returns on the opening curve. Quick Settings decides by the same test, but its
constants were not in the binary; k = 0.02 per DIP and 0.15 s are untuned
starting values. The mouse never drags it, as on Quick Settings.
