# A long conversation is compacted before another account answers it

Platforms: macOS (15 or later), Windows
Needs: two signed-in accounts (Claude and Test A), both with room
Setup: The build under test running, Test A drawing on Claude and open, and an
empty scratch folder holding one text file of about 300 KB. Automatic
compaction on in Claude Code (`/config`). Leave alone: every other
conversation, both accounts' order and targets. Do not run up usage to make an
account full; moving the conversation by hand takes the same path.

1. Open Accounts in Graft and find Compact before changing accounts.
   Expect: it says Off, on a Graft where nobody has changed it. Choose Haiku.
2. In Test A's Code tab start a session in the scratch folder. Send `Remember
   the word heron.`, then `Read the whole text file.`, then `Reply with the
   word ready.`
   Expect: one account answers all three. Note which.
3. In Graft's conversations list move this conversation to the other account.
   Send `Which word did I ask you to remember?`
   Expect: Claude Code says it is compacting, then answers `heron`. The list
   names the other account. `relay asked to compact` is in the log once, then
   `relay summary` with `claude-haiku-5-5` and status 200. Windows writes them
   as `relay.asked-to-compact` and `relay.summary`.
4. Send `Reply with the word again.`
   Expect: it answers at once, with no compacting.
5. Choose Sonnet, quit Graft and open it again. Read the file again in the same
   session, move the conversation back and send `Reply with the word back.`
   Expect: the setting still says Sonnet, the conversation is compacted and the
   log names `claude-sonnet-5-6`.
6. Choose Off. Read the file again, move the conversation and send `Reply with
   the word whole.`
   Expect: it answers with no compacting.

If step 3 or 5 logs a status of 400 or more, note it: the summary was then
written by the conversation's own model.

Afterwards leave it Off and delete the session this case started.
