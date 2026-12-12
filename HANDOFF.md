# Claude Graft handoff

## Signed-out review, 12 December 2026

Keep these fixes for the next release. The branch
`agent/end-to-end-review` starts at `2024164` on main. The Mac build is
from `59d1dfa` and the Windows build from `729acce`.
There is no release, tag, feed, cask or website change.
[Mac 2.3.2](docs/release-notes/2.3.2.html) and Windows 2.2.0 remain current.

## For the next release notes

Opening a shortcut checks the profile it belongs to, including after a
rename. A Windows Open request queued before a profile move or removal
can no longer recreate the old folder. A failed list save stops
removal before the folder goes. See [profiles](notes/opening-profiles.md)
for recovery and the limits on linked folders.

Switching chat sources now hands changes back to the previous source first.
An incomplete history read postpones the change. Sidebar sync restores
earlier writes when a later one fails, even when a profile started without a
pin record. Relay startup keeps edits made to desktop and command-line settings.
Reinstalling a Pi add-on leaves linked and unrecognized files alone.

Account renewal checks the account, organization and permission to make
model requests before replacing the saved login. Shared usage
keeps accounts and borrowers together across failed saves. Queued session
starts recheck eligibility. The relay handles threaded Pi follow-ups on both
platforms. Usage figures, the menu bar and the Windows flyout follow the
current conversation more closely. A crowded dropdown leaves room for the
full footer even when its first frame is short.

Late dictation corrections cannot bring deleted entries back. Search and
exports respect the selected account and visible results. Update recovery
checks which profiles should reopen. A failed cask checkout leaves the
website's update feed alone.

Carry forward the pending Windows notes from `70bfe3a` too. Case-only renames
keep the data, refused removals keep the links, stopping sharing preserves
the source history and failed exports preserve the destination.

## Evidence and remaining checks

The Mac mini passed 2,097 core, 181 relay, 37 opening, 31 storage and 23
native sidebar checks. Layout passed 5,064 checks per language in English
and Russian on Apple silicon and under Rosetta. The ad-hoc app, launcher
and relay contain arm64 and x86_64.
Pi 1.3.0, 1.5.0, 1.5.1 and 1.7.0 each passed 15 checks against a local
stand-in. Pi 1.7.0 also passed all seven combinations of compaction add-ons
from 0.2.0 through 0.6.0. See [the Pi guide](notes/shared-usage-guide/pi.md).

The Windows test PC passed all 829 tests in both Debug and Release and the
[Chromium storage check](Tests/windows-sidebar.cjs). The self-contained x64
build was packaged and inspected locally. The PC had no setup installation
to update, so the installed interface and updater still need a run.
The local report is `Tests/results/review-2026-12-12/report.md`. The earlier
2.3.2 release report was kept on the Air in `Tests/results/release-2.3.2/`.

The [manual cases](Tests/manual/README.md) still cover sign-in,
[account renewal](Tests/manual/account-renewal.md), live usage, account
switching, browser callbacks, microphone dictation and real chat sharing.
Account flows received code review and isolated fixture checks only.
Keep personal accounts out of the signed-out checks.

## At the next approved release

Bump `VERSION` so existing Mac shortcuts pick up their new launcher. Include
the [1.0.x upgrade notice](docs/release-notes/2.3.2.html) in the Mac notes.
Windows waits for signing. Decide which platforms ship before tagging, since
a version tag runs the Windows workflow. Follow the
[release guide](notes/updates-and-releases.md), including clean installs,
updates and the everyday cases. Keep Windows links pinned until a Windows
build ships. The owner still decides whether 2.4's What's New includes the
features introduced in 2.3.1 and 2.3.2.
