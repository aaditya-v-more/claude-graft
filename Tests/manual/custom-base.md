# A new shortcut in a custom Mac folder

Use a disposable, signed-out test installation only. Create two empty local
folders outside Application Support, not on a shared or synced drive. Do not
select an existing profile, sign in or open a chat.

1. In New Shortcut choose Base folder… (Beta). Cancel the picker once.
   Expect: the default still says `~/Library/Application Support`. The
   picker describes the risk and says not to disconnect the drive.
2. Choose the first test folder, type a unique folder name and select Use
   Default. Choose the second folder and select Its own chats.
   Expect: the first folder remains empty. Now only the second path shows.
3. Create the shortcut and open it. Quit that Claude, then reopen it from
   its generated app. Quit it again.
   Expect: a signed-out Claude both times. The profile is a child of the
   second folder, with no copy in Application Support.
4. Rename the second test folder while the test Claude is closed.
   Expect: Open cannot start another profile. Neither Update Shortcut nor
   the generated app recreates the old path. Restore the original name.
5. Remove the shortcut.
   Expect: only removal of the shortcut is offered. The test profile stays.

Afterwards remove only the two folders created for this case.
