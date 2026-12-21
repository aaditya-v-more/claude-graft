# Claude Graft handoff

## Mac 2.3.3 · 21 December 2026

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

Keep the [draft notes](windows/release-notes/next.md) for the next Windows
version. Give them that version's filename before tagging. Do not reuse
2.3.3. Test a trusted, signed setup and the update from 2.2.0 without
disabling protections. A development install is not evidence of that.

Windows `760749c` passed 912 tests each in Debug and Release and four
[storage cases](Tests/windows-sidebar.cjs). The sidebar and Settings fit in
English and Russian. Embedded sign-in stopped at human verification. Repeat
the [two-account case](Tests/manual/projects-and-search.md) and finish the
[everyday cases](Tests/manual/README.md) before shipping Windows. The 2.4
What's New decision remains separate.
