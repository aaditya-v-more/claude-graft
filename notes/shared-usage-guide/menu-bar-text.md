# The text in the menu bar

[Back to shared-usage.md](../shared-usage.md)

Which conversation it names, and when, is in
[dropdown and foreground tracking](dropdown-and-foreground-tracking.md).

**It can be turned off** (`showChatTitle`, on unless turned off), with Show the
title of the conversation in front, beside the icon and name switches in the
dropdown and in Settings. The owner asked for it on 23 December 2026. Off, no
text is drawn at all, "Next: Claude 2" included, so nothing widens the item
again behind the back of somebody who turned it off. Everything else about the
conversation stays: the lit account, the figure, the spoken title and the right
click. It is the same state as text that gave way for lack of room
(`keepReachable`). The switch shows only while something is shared, because
without that there is never any text.

The text is drawn into a picture of fixed width and scrolled inside it, because
text scrolled a character at a time changes width with every letter, and a
status item that changes width moves every item to its left with it.

**What following the screen costs.** Since 2.0 the text runs whenever a
conversation is on screen, so whatever a tick costs is paid all day. Each tick
used to hand the item a new title: the text measured again, a new picture, the
title rebuilt, and then AppKit measuring the item, giving the bar its new
length and rebuilding the spoken title, twelve and a half times a second. With
the look's walk beside it, that held 2.0.1 at about 9% of a core on the
development machine on 9 November, with nothing else asked of it. Now the text
does not move by Graft's hand at all. Moving it by redrawing the button's end
on every tick, with the title, length and spoken title left alone, cut the
moving cost on the Mac Mini only from 4.8 points of a core over idle to 3.7:
AppKit drawing the button was nearly all of it, and drawing the text was
little. So text too long for the width leaves the title a blank picture of the
same width, `NewChatTicker.Picture`'s `image`, and runs in its `strip`, a
clipped view laid over the blank, as a plain layer holding the text twice with
the gap between. A discrete keyframe animation on that layer's position holds
the start for the pause and then steps it at the old speed, so the render
server moves the text and Graft wakes for none of it; the main thread has no
timer and the button is never asked to draw again. The layer is drawn once, and
again only when the bar's appearance or the display's scale changes. It is a
layer rather than a view because AppKit draws a layer-backed view only as far
as it can be seen, which left the text blank past its first 150 points. A
picture rebuilt for the same conversation, new words for its account, carries
on from where the pass was (`tickerStarted`); a new conversation starts its
pass again. Text short enough to stand still is drawn into the title as before.

Where to lay the strip is not published, and working it out failed. Laying
the title out as the button's cell does, centred in its title rect with the
blank at its baseline and moved to the next whole pixel, matched the old
picture on five titles of different widths, all without an icon. The third run
on the Mac Mini, with the icons in front, found still text a pixel above the
same text moving: the icons make the line taller than the text, the title rect
then starts on a half point, and AppKit rounds that half point the other way.
Fitting a rounding rule to nine title shapes still left one wrong, so the rule
was dropped. `Picture.place` instead draws the title once into a picture with
the blank filled in magenta, and lays the strip where the first row the magenta
fills across the whole width begins. Nothing else in a title is 150 points
wide. Over the same nine shapes in the bar, each moving title then started on
the row the still one did.

**The mark is never given to the button itself.** Up to 2.2.1 the blank in the
real title drew itself magenta for the length of a `cacheDisplay` of the real
button. On macOS 27 that call renders the button's layer, and a layer waiting
to be drawn is drawn for the screen first, inside the call, mark and all
(`-[NSViewBackingLayer display]` under `renderInContext:`, read off the stack):
a block of magenta stayed on the bar behind the moving text until something
next changed the title. All it took was a title set again between a drawing
and the look that follows it, which any pass can do. Now a copy of the
button's cell is given a copy of the title whose last picture is a solid one,
and draws it into a bitmap of Graft's own, so nothing attached to the bar can
draw the mark whatever AppKit chooses to draw, and when. On 26 November 2026,
on a status item on the development machine (macOS 27.2.1, both displays 1x),
the copy found the same corner as the real button drawn marked on twelve title
shapes, at one, two and three times scale, the larger two drawn into a picture
and not shown. Copying the cell can ask the button to draw once more, and the
look after that drawing finds the strip already placed. A plain button, as the
suite builds one, rounds a centred title to whole pixels when it draws itself
and the copy does not, so there the column can be a point out and the check
allows it; the row, which is what the icons once threw off, agreed everywhere.
A twin button drawn by AppKit in a window of its own matched the plain button
and stood a point low for the status item, whose button the bar itself places.
Older systems have not been looked at.

The blank is kept out of the image cache (`cacheMode = .never`) so each drawing
of the button is heard of, and still text with it so the two are drawn the same
way; the button draws either only when it draws itself, which is not on any
tick. Its handler calls `place` a turn of the run loop later, so the measuring
uses the geometry the title was drawn in. A title of the same pieces, size and
scale it has already placed for is not measured again. The title is built anew
on every pass, so it is compared by its words, its fonts and the sizes of its
pictures rather than as an object, which never matched and had every pass
measure again. A title no longer ending in that blank hides the strip. Captured from the bar, the
strip and the old picture differed by at most 19 of 255 in any channel, all on
the text's edges, which is the blending of a separate layer. The fourth run on the Mac Mini
saw still and moving text begin on the same row and column as 2.0.1's. Only 1x
has been measured on a screen. At 2x the picture is in the button's own pixels,
so the same reading holds, unchecked on glass.

The suite's own check of this draws a plain button on whatever screen is the
main one, and until 28 November 2026 had only ever run at 1x. With a 2x
wide-gamut panel as the main screen it failed twice over: the green it looks
for is kept there with its red near a half, which the test took for no green
at all, and the plain button drew its picture half a point, one pixel of that
screen, above where the copy found it (4.5 against 5.0, the column 119.0
against 119.5). The check now knows the green on such a screen and allows that
one pixel of row at 2x, as it allows a point of column, and holds the row
exactly at 1x. Which of the two a status item agrees with at 2x is the part
still not looked at on glass.
