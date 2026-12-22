# Claude Graft handoff

## 2.3.4 development · 22 December 2026

The next build adds per-account weekly targets and lender usage (#78),
optional return to the preferred account and lasting manual choices (#86),
an optional custom base for new Mac profiles (#80), and Use own account under
Shared usage, which can leave Claude Code to the accounts a Claude draws on.
Automatic return is off by default and own accounts are on. The Mac launcher
changed, so its version stamp had to change. No release, tag, feed, download
or cask change. The public versions remain Mac 2.3.3 and Windows 2.2.0.

Mac source `bbf4a47` passed 2,293 core, 202 relay and 22 Pi checks, and 5,117
layout checks in each of English and Russian, on macOS 27. The Russian Add
button was shortened after that, because on the macOS 26 that CI runs its row
wrapped and the page no longer fitted. The 40 signed-out opening checks
and the build for both architectures last ran on 21 December, before own
accounts could be turned off; run them again before a release.

Windows `d28f1c1` passed 932 tests in each of Debug and Release. On its
development install the switch was used for a Claude, the command line and Pi,
through a restart, in Russian, with no lender signed in, and with the last
lender removed or deleted. This is not a setup test.

Next: run the [weekly target and return case](Tests/manual/weekly-target.md)
and the [own account case](Tests/manual/own-account-off.md) with eligible test
accounts, and the [custom folder case](Tests/manual/custom-base.md), before
shipping. Routing and resets were exercised against a stand-in, not live
account limits. The [update notes](docs/release-notes/2.3.4.html) and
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
