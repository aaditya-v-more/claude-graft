# External Claude Code sign-in, sharing and account order

Platforms: Windows
Needs: installed build and a disposable Windows user with Claude Code installed. Use two accounts approved for short test conversations.

1. Before signing in, open Claude Code CLI. Check the terminal sign-in instruction.
2. Sign in to Claude Code from a terminal. Reopen the page and check the address agrees with the terminal.
3. Select Change Order and choose a manual order in Accounts. Return to Claude Code CLI and check it reads My order.
4. Repeat in Russian with Narrator. Confirm keyboard navigation reaches Change Order.
5. Sign out in the disposable terminal and reopen the page. Restore the starting order and language.
6. Sign in again and add a different lender. Start a new terminal session and select that lender on the **Claude Code CLI** row under **Next conversation**. Start a short conversation. In the tray's **Conversations → Open → CLI**, expect a transcript title and the chosen lender's name. Change the answering account and check that the next turn uses it.
7. Open an editor or other app that starts Claude Code with the default user settings. Repeat the short test. Open a Code tab in a Claude Desktop profile that shares nothing and verify it can still answer on its own account.
8. Quit Graft from the tray. The two proxy lines should be out of the disposable user's Claude Code settings. The terminal session started while those lines were present should still answer, and a new terminal should reach the service directly.
9. Reopen Graft and remove the lender. Check that a custom `HTTPS_PROXY` or `NODE_EXTRA_CA_CERTS` in the disposable settings is preserved and the CLI page reports the conflict.

Restore the disposable user's original Claude Code settings and sign out.
