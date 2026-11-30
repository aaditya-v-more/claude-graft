# The next conversation starts on the account chosen for it, and only that one

Platforms: macOS (15 or later)
Needs: two signed-in accounts (Claude and Test A)
Setup: The build under test running, its item in the menu bar and Show
Conversations in Menu Bar on, as it is unless turned off, so the conversations
item (the speech bubbles at the end of Graft's item, past a hairline) is there. Test A drawing on Claude
(`shared-usage.md` step 1) and open. An empty scratch folder for the sessions.
Graft's window, dropdown and conversations item closed. Leave alone: every
conversation in Test A other than the ones this case starts, its sidebar and
its settings.

1. In Test A's Code tab start a session in the scratch folder and send
   `Reply with the word first.` Open the conversations item.
   Expect: the session is listed with a chip reading "Auto · X", X being the
   account that answered it. Above it a "Next conversation" row reads "in
   Test A" with a chip reading Automatic. Call the other account Y.
2. Close the item, bring Test A forward and right-click Graft's first item
   with a real right-button click.
   Expect: the session's title, Automatic and both accounts as before, then
   "Start the next conversation in" with Automatic ticked and both accounts,
   each with its five-hour figure. Choose Y.
   Expect: within about two seconds the bar's text reads "Next: Y", Y's icon
   is the one lit in the strip and the figure is Y's. A second right click
   shows Y ticked and "Until" a time ten minutes on. In the conversations item
   the Next conversation row's chip names Y, the row says until when, and a
   cross is beside it.
3. Start a new session in the same folder and send
   `Reply with the word second.`
   Expect: Y answers it. Within about five seconds the bar names the new
   session with Y, the Next conversation row reads Automatic again, and the
   new session's chip reads Y, without "Auto". The diagnostics log has one
   `relay next conversation` line.
4. Start a third session and send `Reply with the word third.`
   Expect: it is answered as step 1's was, "Auto · X": the choice was used
   once.
5. In the conversations item choose Y from the Next conversation row's chip,
   then press its cross. Start a session and send `Reply with the word fourth.`
   Expect: the bar's text goes back to the conversation on screen as soon as
   the cross is pressed, and X answers.
6. Choose Y for the next conversation. Send `Reply with the word again.` in
   the session from step 3.
   Expect: Y answers it, as before, and the bar still reads "Next: Y": a
   conversation already under way does not use up the choice.
7. Only where whoever runs the case can put the Mac to sleep and wake it: with
   Y still chosen, choose Sleep from the Apple menu, wake the Mac and unlock
   it.
   Expect: the bar no longer reads "Next: Y" and the row reads Automatic.
8. Optional, eleven minutes: choose Y, start nothing for eleven minutes, then
   start a session and send `Reply with the word late.`
   Expect: by the eleventh minute the bar has gone back to the conversation on
   screen and the row reads Automatic, and X answers.
9. Optional, where the command line draws on an account
   (`claude-code-cli.md`): with a terminal in front, open the conversations
   item.
   Expect: a Next conversation row for the command line and none for Test A.
   Choose an account in it, then run `claude -p "Reply with the word cli."`
   in the scratch folder.
   Expect: that account answers, and the row reads Automatic again.

Put back: every Next conversation row reads Automatic. The scratch sessions
may stay; nothing else in Test A or the command line's settings was changed.

Pass when: a choice for the next conversation is offered from both the right
click and the conversations item, the first conversation begun after it starts
on the account chosen and keeps it, the one after goes by the order, and the
choice can be taken back and runs out on its own.
