# Claude Graft handoff

## Prepare 2.3.3 for Mac and Windows · 20 December 2026

This is a candidate, not a release. Mac 2.3.2 and Windows 2.2.0 remain the
downloads. The [Mac update notes](docs/release-notes/2.3.3.html) include the
1.0.x backup warning. The [Windows notes](windows/release-notes/2.3.3.md)
cover the changes since 2.2.0. The new version makes existing Mac shortcuts
pick up the new launcher.

**Hold the tag.** Windows needs a trusted signature that works with Smart App
Control. The development install is not evidence of that. A version tag
starts the Windows build, so confirm signing and get approval to ship both
systems before tagging. Do not move the Windows download links yet.

## Evidence and open checks

At `16d1f87` the Mac passed 2,210 core checks on Apple silicon and under
Rosetta, 5,069 layout checks per language in English and Russian, 39 opening,
35 storage, 23 native sidebar, 181 relay and 22 Pi checks. The app, launcher
and relay each contain arm64 and x86_64. The Mac notes and site fit at 320,
390, 844 and 1,280 points. With the count fix at `6f8faaf` both architectures
passed 2,213 core checks and both languages passed the same layout checks.
Projects, Artifacts and Search Chats each showed the single-item label.

Two free accounts loaded Projects and Artifacts on Mac in isolated storage.
Both survived a restart and cancelling a sign-in. Removing one left the
other able to refresh. Both were signed out afterwards. This does not test
paid usage, borrowing or the contents of anyone's chats.

Windows `760749c` passed 912 tests each in Debug and Release and four
[storage cases](Tests/windows-sidebar.cjs). Applying
`2.3.3-dev.20261220053034` restarted the installed copy with matching files.
The expanded sidebar and five Settings pages fit at minimum, default and
maximised sizes in English and Russian, including the extra taskbar options.
The embedded sign-in stopped at human verification. Repeat the
[two-account case](Tests/manual/projects-and-search.md) on Windows before
shipping. The local report is in `Tests/results/review-2.3.3-20261220/`.

## Next release steps

1. Freeze one commit for both builds. Recheck the
   [release guide](notes/updates-and-releases.md) and run the full suites
   on it. Verify the signed Windows install and update without turning off
   protections. Finish the [everyday cases](Tests/manual/README.md),
   including [renewal](Tests/manual/account-renewal.md), usage, dictation
   and sharing on approved scratch profiles.
2. Once approved, stage **one draft**. Check the universal Mac archive,
   disk image, staged update feed, signatures and matching cask checksum.
   Check the Windows x64 setup, update packages and `releases.win.json`.
   All files must be there before making a prerelease: it is immutable too.
3. Run distribution checks on the prerelease. Follow the
   [install and update case](Tests/manual/release-install.md) with clean
   and previous installations on each system, including Mac 2.3.2 and
   Windows 2.2.0. Use the downloads, not local builds. Check that settings,
   shortcuts and sign-ins survive. Stop on a failure; an immutable build
   needs a new number for a fix.
4. After both systems pass and publication is approved, promote together.
   Publish the Mac feed and cask, point Windows links at the shipped setup
   and verify the live downloads and both updaters. The 2.4 What's New
   decision remains separate.
