# Claude Graft handoff

## 2.3.4 development · 23 December 2026

The next build adds per-account weekly targets and lender usage (#78),
optional return to the preferred account and lasting manual choices (#86), an
optional custom base for new Mac profiles (#80), Use own account under Shared
usage (#90), compacting a long conversation before another account answers it
(#92), and on Mac a switch for the conversation title in the menu bar.
Automatic return and compacting are off by default; own accounts and the title
are on. The Mac launcher changed, so its version stamp had to change. No
release, tag, feed, download or cask change. The public versions remain Mac
2.3.3 and Windows 2.2.0.

At `eefb5dc` the Mac source passed 2,304 core and 234 relay checks, the build
for both architectures, and 5,122 layout checks in each of English and Russian.
On a clean Mac the title switch took the text out of the menu bar and put it
back, with an invented conversation. Real Claude Code, 2.1.335 and 2.1.354,
compacted and moved through its relay to a stand-in service. The 22 Pi checks last ran on
`bbf4a47`, and the 40 signed-out opening checks on 21 December, before either
of the last two features; run them again before a release.

Windows passed 935 tests in each of Debug and Release. On its development
install the compacting setting started Off, was changed, kept through a restart
and read in Russian. Real Claude Code has not been run through the Windows
relay for this, and it is not a setup test.

Next: with eligible test accounts run the
[compacting case](Tests/manual/compact-before-moving.md), which settles whether
the service accepts a summary request the relay rewrote, the
[weekly target and return case](Tests/manual/weekly-target.md) and the
[own account case](Tests/manual/own-account-off.md), and then the
[custom folder case](Tests/manual/custom-base.md), before shipping. Routing and
resets were exercised against a stand-in, not live account limits. The
[update notes](docs/release-notes/2.3.4.html) and
[Windows notes](windows/release-notes/2.3.4.md) are ready for review.

## Last Mac release · 2.3.3

[Mac 2.3.3](https://github.com/aaditya-v-more/claude-graft/releases/tag/v2.3.3)
is `db319eb`. The [update notes](docs/release-notes/2.3.3.html) include the
backup warning for 1.0.x. The [Mac-only list](windows/mac-only.txt) keeps
Windows packages out of this tag. Leave Windows downloads on 2.2.0.

The application code is unchanged from `1a3c499`. On Mac it passed 2,213 core
checks on each architecture, 5,069 layout checks in each of English and
Russian, 35 storage, 23 native sidebar, 181 relay and 22 Pi checks. A new
signed-out profile occasionally opened behind another window. This also
happened on 2.3.2; three repeat runs passed all 39 opening checks. Keep
investigating focus separately.

Two free accounts loaded Projects and Artifacts in isolated storage. Both
survived a restart and cancelling a sign-in. Removing one left the other able
to refresh. Both were signed out afterwards. This does not cover paid usage,
borrowing or the contents of anyone's chats.

The [staged checks](https://github.com/aaditya-v-more/claude-graft/actions/runs/50736857956)
verified the signed archive and disk image checksum. On a clean Mac the
Safari download opened through Privacy & Security. The staged cask installed,
opened and uninstalled. Keep the tap on its release branch during that
[install check](Tests/manual/release-install.md): an automatic update can
switch it back to main. On a second Mac, 2.3.2 offered and installed 2.3.3.
The settings and shortcut survived, and the refreshed shortcut opened its
signed-out profile. The test feed override was removed afterwards.

Next Mac work: follow up the intermittent focus change and finish the
[signed-in cases](Tests/manual/README.md) on approved test accounts. Follow
the [release guide](notes/updates-and-releases.md) for the next version.

## Windows

Do not reuse 2.3.3. Test a trusted, signed setup and the update from 2.2.0 without
disabling protections. A development install is not evidence of that.

At `760749c` the sidebar and Settings fit in English and Russian.
Embedded sign-in stopped at human verification. Repeat
the [two-account case](Tests/manual/projects-and-search.md) and finish the
[everyday cases](Tests/manual/README.md) before shipping Windows. The 2.4
What's New decision remains separate.
