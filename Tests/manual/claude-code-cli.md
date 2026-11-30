# Claude Code in a terminal draws on Claude's account, and backs out cleanly

Platforms: macOS (15 or later)
Needs: two signed-in accounts (Claude and Test A), and Claude Code signed in
Setup: The build under test running. Claude and Test A signed in to different
accounts. Nothing lent yet: no page's Shared usage lists an account. Claude
Code installed with its native installer and signed in by running `claude` in
Terminal (**Owner:** the sign-in code). Show Conversations in Menu Bar on, in
Settings. Before anything else, copy the settings file Claude Code reads:
`cp ~/.claude/settings.json ~/claude-settings-before.json`. Where there is no
such file, run `echo '{}' > ~/claude-settings-before.json` instead, and note
that there was none.

Leave alone: the shell's own files (`~/.zshrc` and the like), every other file
in `~/.claude`, Claude Code's keychain item, and every conversation but the ones
this case starts. Run each `claude` in a new, empty scratch folder.

1. In Graft's window select Claude Code CLI in the sidebar.
   Expect: "Signed in as" and Claude Code's address, with its organization if
   it has one, and "Not sharing". Order of use names the order the Accounts
   page has chosen; Change Order… opens the Accounts page.
2. Back on Claude Code CLI, under Shared usage choose Add an Account, then
   Claude.
   Expect: Starting, then Sharing within about 30 seconds.
   `~/.claude/settings.json` has an `env` block with `HTTPS_PROXY` set to
   `http://127.0.0.1:47823` and `NODE_EXTRA_CA_CERTS` naming `relay-ca.pem` in
   Graft's `pool` folder. Comparing it with the copy,
   `diff ~/claude-settings-before.json ~/.claude/settings.json` shows those
   lines and nothing else.
3. In a new Terminal window run `claude` and send `Reply with the word ready.`
   Expect: the answer arrives, with no error about a proxy or a certificate.
   The second menu bar item lists the conversation under All and CLI, with a
   terminal for its icon, "in Claude Code CLI" under its title, and the
   account that answered on its chip.
4. Open the chip's menu and choose the account not answering, then send
   `Reply with the word moved.` Open the menu again and choose Automatic.
   Expect: the menu is headed "Accounts Claude Code CLI draws on" and offers
   Automatic, Claude Code CLI and Claude, nothing else; Test A is not among
   them. The answer arrives and the chip names the account chosen.
5. Open Test A from Graft. In its Code tab start a session and send
   `Reply with the word ready.`, then quit Test A.
   Expect: the answer arrives from Test A's own account, with no error about a
   proxy or a certificate, although Test A shares nothing.
6. Where T3 Code is installed, start a Claude session in it and send
   `Reply with the word ready.` If its Providers page says `claude` was not
   found on PATH, first give Claude's Binary path there the full path to
   `claude`.
   Expect: the answer arrives, and the conversation is listed under CLI once,
   by the name T3 Code gives the thread, with no untitled row beside it.
7. Leave the step 3 `claude` running. Quit Graft from Quit in its dropdown.
   Expect: `diff ~/claude-settings-before.json ~/.claude/settings.json` prints
   nothing; a file Graft made is left holding `{}`. The step 3 session still
   answers `Reply with the word still.` A `claude` started in another new
   window answers on Claude Code's own account.
8. Quit both `claude` sessions. Open the build again, remove Claude from
   Claude Code CLI's Shared usage with the minus button, and quit Graft.
   Expect: within about 30 seconds no relay is running (`pgrep -fl graft-relay`)
   and nothing listens on port 47823. The diff in step 7 still prints nothing.
   Delete `~/claude-settings-before.json`, and `~/.claude/settings.json` too
   where there was none before.

Pass when: a terminal `claude` is answered by the account Graft lends it, a
choice on the second menu bar item moves it, a Code tab in a profile that
shares nothing keeps working while the lines are in, and quitting leaves the
settings file as it was before the case.
