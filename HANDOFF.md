# Claude Graft handoff

**State, 2 Dec:** 2.3.2 is released for the Mac; Windows stays on 2.2.0. It is
main at `9c1220b`, which brought Pi's threads through the relay, the relay's own
"request too large" and Reinstall Add-on in through
[#76](https://github.com/aaditya-v-more/claude-graft/pull/76), plus the version
and the notes, tagged `v2.3.2` at `f5c38ed`. It is listed in
`windows/mac-only.txt`, so every Windows link stays on v2.2.0's setup, and the
cask points at 2.3.2. Nothing is in flight. The one uncommitted change in the
main checkout, a paragraph on Smart App Control in
`notes/updates-and-releases-guide/signing-and-versioning.md`, predates the
release and was left as found.

**Checked before publishing:** the Air ran a build of #76 for the afternoon:
Pi's conversations went through the relay as threads, follow-ups carrying
0.3–6 KB, and the median turn fell from 43.8 s to 7.8 s. In that time it left no
crash reports or errors in the diagnostics log, the support folder stayed at
95 MB, and Graft and the relay used about 4.5% and 1.4% of a core while the Air
was swapping hard. On a macOS 27.2 test machine, from #76's first commit: the
suite 1986/1986, relay 171/171, Pi 22/22; the layout check ran in CI. On the Air,
from the tag: the release build with its suite, and the Pi run 22/22 with this
Mac's Pi 1.7.0 and its add-ons. Then Distribution Checks against the
prerelease, and its disk image matching the cask's sha256, 2.3.2, arm64 and
x86_64, signature verified. The evidence is local, in
`Tests/results/release-2.3.2/`; read `report.md` there first.

**Not checked:** a Mac updating itself through the staged feed (the Air takes
2.3.2 from the live one on its hourly check), a clean Mac (the disk image
dragged in on a machine that never had Graft, and `brew install`), the Privacy
& Security step for a downloaded image, the layout, opening and sidebar checks
on a test machine, and anything on Windows.

**Windows:** nothing ships for it until its builds are signed. Since 24 Nov,
Smart App Control on the Windows test PC enforces and refuses every unsigned
build, and a person with it on would meet the same refusal. The Windows half of
the 2.3.1 review fixes is on main and waits for the next Windows release: a path
that differs only in case keeps its data; a shortcut and its links stay when the
data cannot be removed safely; stopping chat sharing keeps the source history; a
failed export keeps the destination. Those lines go into
`windows/release-notes/<version>.md` then, and `70bfe3a`'s message has them.

**Open for the owner:** What's New is kept per major.minor, so 2.3.1 and 2.3.2
announce nothing. Their features could be announced in 2.4's What's New, which
is an interface change and needs approval first.
