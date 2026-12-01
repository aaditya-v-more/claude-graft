# Claude Graft handoff

**State, 1 Dec:** 2.3.1 is released for the Mac; Windows stays on 2.2.0. It is
main at `5387919`, the build the Air ran for a day as 2.3.0.5, plus the three
review fixes, merged through
[#71](https://github.com/aaditya-v-more/claude-graft/pull/71) and tagged
`v2.3.1`. It is listed in `windows/mac-only.txt`, so every Windows link stays
on v2.2.0's setup, and the cask points at 2.3.1. Nothing is in flight. The one
uncommitted change in the main checkout, a paragraph on Smart App Control in
`notes/updates-and-releases-guide/signing-and-versioning.md`, predates the
release and was left as found.

**Checked before publishing:** resource use on the Air after 23 hours (Graft
2.1% of a core and about 150 MB, the relay 0.6%, no crash or hang reports). On
the Mac mini, from the tagged source: the suite 1981/1981, relay, sidebar 23/23,
Pi 13/13, layout 4723/4723 in English and Russian, opening 31/31. Then the
release build, Distribution Checks against the prerelease, and the mini
updating itself from 2.3.0 through the staged feed, with every page, the
dropdown and the conversations list working afterwards. The evidence is local,
in `Tests/results/release-2.3.1/`; read `report.md` there first.

**Not checked:** a clean Mac (the disk image dragged in on a machine that never
had Graft, and `brew install`), the Privacy & Security step for a downloaded
image, a conversation sent through the relay on the mini, and anything on
Windows.

**Windows:** nothing ships for it until its builds are signed. Since 24 Nov,
Smart App Control on the Windows test PC enforces and refuses every unsigned
build, and a person with it on would meet the same refusal. The Windows half of
the review fixes is on main and waits for the next Windows release: a path that
differs only in case keeps its data; a shortcut and its links stay when the data
cannot be removed safely; stopping chat sharing keeps the source history; a
failed export keeps the destination. Those lines go into
`windows/release-notes/<version>.md` then, and `70bfe3a`'s message has them.

**Open for the owner:** What's New is kept per major.minor, so 2.3.1 announces
nothing. The five features could be announced in 2.4's What's New, which is an
interface change and needs approval first.
