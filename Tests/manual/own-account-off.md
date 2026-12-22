# A Claude whose own account is off leaves Claude Code to the others

Platforms: macOS (15 or later), Windows
Needs: two signed-in accounts (Claude and Test A), both with room
Setup: The build under test running, Test A drawing on Claude alone
(`shared-usage.md` step 1) and open, and an empty scratch folder for the
sessions. Note Test A's five-hour figure. Leave alone: every other
conversation, both accounts' order and targets. Do not run up usage to make an
account full.

1. Open Test A's page in Graft and find Use own account under Shared usage.
   Expect: it is on. Its ⓘ, or the section's on the Mac, says what stays with
   the signed-in account. A Claude that draws on nobody has no such switch.
2. Turn it off. In Test A's Code tab start a session in the scratch folder and
   send `Reply with the word first.`
   Expect: Claude answers it, and the conversations list says so. Test A's
   five-hour figure does not move, and the menu for that conversation offers
   Claude and no longer Test A.
3. In the same session ask `List my artifacts.`
   Expect: Test A's own artifacts, not Claude's.
4. Quit Graft and open it again. Send `Reply with the word second.`
   Expect: the switch is still off and Claude answers.
5. Turn it on. Start another session with Test A first in My order and send
   `Reply with the word third.`
   Expect: Test A answers.
6. Turn it off and take Claude out of the list, confirming.
   Expect: the switch goes with it. A new session is answered by Test A. Add
   Claude again: the switch is on.

Afterwards leave the switch on, the order as it was, and delete the sessions
this case started.
