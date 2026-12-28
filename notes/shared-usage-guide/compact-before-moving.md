# Compacting a conversation before it changes accounts

[Back to shared-usage.md](../shared-usage.md)

Asked for by the owner on 23 December 2026: when a conversation goes to another
account because the first ran out, or by hand, compact it on the way with a
cheap model. The next account holds none of its prompt cache, so its first
request writes the whole conversation again at the price of the conversation's
own model. **Compact before changing accounts**, on the Accounts page, is Off
until Haiku or Sonnet is chosen. It first defaulted to Haiku; the owner made it
opt-in the same day, before any release, and compacting does lose detail. It is
one setting for everything that shares, kept as `compactWith` in
`usage-sharing.json`; absent or unknown is Off.

**Claude Code does the compacting; the relay only asks for it.** There is
nothing to install in a Claude. Claude Code answers `prompt is too long: N
tokens > M maximum` by having what it holds summarized, keeping the latest
messages word for word, reopening the files it was working in and sending the
turn again. So when a long conversation's next turn is about to go to another
account, the relay answers it with that 400 itself (`PoolCompaction.refusal`)
and nothing reaches either account. The gap between the two numbers is how much
Claude Code thinks it must drop, so a gap of one keeps the most. It takes no
lesson about the model's context window from them.

**When it asks** (`PoolState.moves`, and the check before the attempt in
`Exchange`):

- `x-claude-code-request-class` is `main`. Claude Code marks each request
  `main`, `compaction`, `subagent` and so on. One without the header is never
  asked, since a version that cannot compact shows the refusal to the person.
- The account about to answer is not the one that last answered a turn of the
  conversation itself (`turnsBy`; a subagent answered elsewhere takes nothing
  along), or, before this relay has seen one, the one Graft handed over, or the
  sender's own.
- That account has room, and any passed over on the way had none or had a
  refused login. A busy service is a detour and moves nothing.
- The messages come to 40,000 tokens at four characters each. A compacted
  conversation still opens at around half that.
- The request can move, is not a conversation's first, and is not a continued
  thread. That one carries only its newest turn: it goes to the new account,
  gets `thread_not_found`, and the whole conversation that follows is judged.
- Claude Code compacts by itself. With that off it prints "Prompt is too long"
  and the turn is lost, so `autoCompactEnabled` is read from
  `~/.claude/settings.json`, then `~/.claude.json`, and `DISABLE_COMPACT` or
  `DISABLE_AUTO_COMPACT` under `env` in the settings.

**It asks once for each move.** A turn that comes back with no summary
requested in between goes through whole, and that Claude is left alone for a
day (`relay asked to compact`, `relay compaction ignored` in the log). This is
what catches a switch the relay cannot see, such as a variable set in a shell:
one turn is lost and no more.

**The summary is written by the account it moves to,** the only one with room.
The relay swaps the model in that one request and removes what belongs to the
old one: `fallbacks`, `speed`, the cache marks, since nothing reads that prompt
again, and an effort above medium. Tool inputs and schemas are left as they
are. If the cheaper model is refused for anything but the account being out,
the request is sent again as Claude Code wrote it. Only the first summary of a
move is rewritten; ordinary compactions keep the conversation's own model.

**Measured** with Claude Code 2.1.335 and 2.1.354 through the relay to a
stand-in service: between turns, in the middle of a task using tools, by hand,
with the cheaper model refused and with automatic compaction off. The first
request after a move went from 401 KB to 55 KB, and from 299 KB to 137 KB where
one large recent turn was kept word for word.

**Not known yet.** No real account has answered a rewritten summary request.
Claude Code's billing line carries a value that looks like a digest of the
body, which the rewrite no longer matches; if the service minds, the summary is
written by the conversation's own model instead. If every attempt at a summary
fails, that turn ends with "Prompt is too long" and the next goes through
whole. A side chat whose transcript is not written yet can be compacted when it
did not have to be. [The case](../../Tests/manual/compact-before-moving.md)
runs it on real accounts.

**Pi is left out:** its conversations move whole. `./test-relay.sh` and
`RelayRoutingTests` cover the rules above; both point the relay at an empty
settings folder, so a test never depends on the machine's own Claude Code.
