# Pi draws on another account, through a cold compaction, and backs out cleanly

Platforms: macOS (15 or later)
Needs: two signed-in accounts (Claude and Test A), and Pi signed in to Anthropic
Setup: The build under test running. Claude and Test A signed in to different
accounts. Pi 1.7 or later installed, with `@gotgenes/pi-anthropic-auth`,
`pi-cold-compact` and `pi-cache-keeper` among the packages `pi list` shows, and
signed in to Anthropic on Claude's account with `/login anthropic` inside Pi
(**Owner:** the sign-in code). Nothing lent to Pi yet: Pi's page in Graft lists
no account under Shared usage. Before anything else, copy Pi's settings with
`cp ~/.pi/agent/settings.json ~/pi-settings-before.json`, note what
`ls ~/.pi/agent/extensions` lists, and on Graft's Accounts page note which order
is chosen.

Leave alone: Pi's `auth.json`, its packages, every other file in `~/.pi`, and
every Pi session but the ones this case starts. Run each `pi` in `~/pi-case`,
made empty for the case with `mkdir ~/pi-case`.

1. In Graft's window select Pi in the sidebar.
   Expect: "Signed in as" and Claude's address, and "Not sharing". Change
   Order… opens the Accounts page.
2. Back on Pi, under Shared usage choose Add an Account, then Claude, then add
   Test A the same way.
   Expect: Claude's row says "Same account as Pi". The page says Starting, then
   Sharing within about 30 seconds. `ls ~/.pi/agent/extensions` lists
   `claude-graft.ts` beside what it listed before, and
   `diff ~/pi-settings-before.json ~/.pi/agent/settings.json` prints nothing.
3. On the Accounts page choose My order and put Test A first. Set
   `"minTokens": 1000` under `coldCompact` and `"keepRecentTokens": 1` under
   `compaction` in `~/.pi/agent/settings.json`, adding either block where it is
   missing. In a new Terminal window run
   `cd ~/pi-case && PI_CACHE_RETENTION=short pi` and send
   `Reply with the word ready.`
   Expect: the answer arrives, with no error. Within 30 seconds the second menu
   bar item offers Pi beside All, Desktop and CLI, and under Pi lists the
   conversation as "Reply with the word ready.", its chip naming Test A. Run
   `/name Pi case` in the same Pi.
   Expect: within 30 seconds the row is named "Pi case".
4. Wait six minutes, then send `Reply with the word back.` in the same Pi.
   Expect: Pi first says the prompt cache expired and it is compacting, then
   shows a Cold compact card naming the model that wrote the summary, not one
   saying it failed, and then the answer. The row named "Pi case" is still the
   only Pi conversation listed, and its chip still names Test A.
5. Quit Graft from Quit in its dropdown and send `Reply with the word still.`
   in the same Pi.
   Expect: the answer arrives. `ls ~/.pi/agent/extensions` still lists
   `claude-graft.ts`.
6. Open the build again. On Pi's page remove Test A and Claude with the minus
   buttons, then send `Reply with the word home.` in the same Pi.
   Expect: "Not sharing" within about 30 seconds, and `claude-graft.ts` is no
   longer listed. The answer arrives. A `pi` started in another new window in
   `~/pi-case` answers `Reply with the word fresh.`
7. Quit both `pi` sessions and Graft. Put the order on the Accounts page back as
   noted, run `cp ~/pi-settings-before.json ~/.pi/agent/settings.json`, then
   delete `~/pi-settings-before.json` and `~/pi-case`.
   Expect: `ls ~/.pi/agent/extensions` lists what it listed before the case.

Pass when: Pi is answered by the account Graft lends it, a cold compaction's
summary and the message after it are answered on that same account, a Pi
session already running keeps answering when Graft quits and when Pi stops
borrowing, and nothing in `~/.pi` is left changed by Graft.
