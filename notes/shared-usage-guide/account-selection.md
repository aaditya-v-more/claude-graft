# Account selection

[Back to shared-usage.md](../shared-usage.md)

## Which account answers

**Only the sender and the accounts it names are asked,** one account counted
once, an account being a login in one organisation
([relay-lifecycle-and-identity.md](relay-lifecycle-and-identity.md)). An
account has room while its login has not been refused, the service has
not said no, its five-hour window is under 98% and its week under 99%, a window
whose reset has passed counting as empty. Those with room go in the order
somebody set under Accounts, for the accounts it names, and then by the
soonest weekly reset, an unknown reset after every known one, and a tie to the
sender, since staying costs nothing. The sender's own account takes its place
in that order; it goes last when it has none; the request then
goes out as Claude sent it and the service decides.

Whatever its rank, the sender's account is also the last attempt, asked a
second time when it ranked first and was found full, because the last answer is
the one delivered and a lent account's answer is about a login Claude Code
never sent: a 401 for a lapsed lent login, a 403 for a model its plan lacks, a
429 with its own reset times. Until 2.0.1 the sender was appended only when it
had no room, so a sender ranked first — a sooner reset, or nothing known about
either account — and full on what the Chat tab had spent unseen passed the
request to the lender as the last attempt, and Claude Code got whatever the
lender said.

**The order is a person's to set.** Left alone, the account whose week ends
soonest goes first, since what it has left is lost soonest. The Accounts page
lists every account in the order in effect and moves one up, down or to the
front; the choice is `first` in `usage-sharing.json`, handed to the relay with
every configuration and matched by account. It names only what was moved, and
any account not named follows by its reset, so one added later needs no place
given to it. "By weekly reset" empties the list.

**Room is room for the model being asked for.** Some plans count a week of one
family of models on its own and some lack a family altogether, so an account
can be out of one model with most of its week left. A refusal naming such a
limit — a 429 whose `anthropic-ratelimit-unified-representative-claim` begins
`seven_day_`, which is how Claude Code 2.1.330 matches them to models — shuts
the account for that family until the reset named and leaves it open to every
other; the account is not marked full. A 403 or 404 from a borrowed login, for
a request that could be read and continues no thread, is taken for a plan
without the model and remembered for an hour (`refusalMemory`); an answer for
that family forgets it at once. What the usage endpoint says of each model's
own week reaches the relay as `PoolLimits.models` with every configuration, so
an account already out of a model is passed over for it without being asked.
With account 1 set first and out of Fable, a Fable conversation begins on
account 2 while Opus and Sonnet still begin on account 1. No live refusal
naming a model's week has been seen yet: the stand-in service in
`./test-relay.sh` sends them, and the header names are read from Claude Code.

**A plan that sells a model apart refuses it like a busy service.** Seen live
on the Mac Mini on 26 November 2026: a Pro login asked for Fable, which its
model menu lists as "Requires usage credits", answered 429 with no
`anthropic-ratelimit-unified-*` header at all. The relay took that for the
service being busy, left the whole account alone for a minute, and would have
asked it for Fable again every minute after; a Sonnet conversation begun
inside that minute would have started on the other account and stayed there.
Only the body tells the two apart, so every request to a lent account now asks
for `Accept-Encoding: identity`, and a 429 whose error says `credits_required`
in its `details`, or "usage credits are required" or "extra usage is required"
in its message — how Claude Code 2.1.331 matches it — is a plan without the
model: that family is shut on the account for an hour, the request goes home,
and every other model still starts there. The same day, with the relay
replaced: Fable was refused and logged as `credits_required`, a Sonnet
conversation half a minute later began on that account, and the next Fable one
was not offered to it.

**A new conversation goes by the order, and nothing in the app says
otherwise.** On 26 November 2026 the owner asked that a conversation be kept in
the Claude it started in. What was meant was the staying described below: a
conversation come back to days later, after a week has reset, still answered by
the account that began it. What was built besides was a start at home, a
conversation beginning on the account of the Claude it was opened in ahead of
the ranking, on by default with a switch in Settings to turn it off. Two days
later three Opus conversations opened in Claude, whose week ended on the 30th,
began there and not on Claude 2, whose week ended on the 29th and which the
Accounts page listed first, and the owner said which of the two had been
wanted. The switch is gone and the app sends no `ownFirst`. The relay and
`PoolPolicy.order` still take one, which nothing sets and `./test-relay.sh`
still exercises; a relay that is told nothing goes by the order. It shipped in
no release.

**The next conversation can be sent somewhere by hand, and only that one.**
Asked for by the owner on 29 November 2026: a way to start a new conversation
on another account without changing the order or moving anything under way.
The right click on the item and the dropdown's Claude Code section offer it for
the Claude in front, which is the one about to get the new conversation. The
conversations item offers it above its list for that Claude and for the command
line, which begins conversations of its own; the relay gives the command line's
choice out the same way, since it is a member like any Claude. Graft
keeps the choice in `next` in `usage-sharing.json`, naming its Claude, and
hands it to the relay with every configuration, so a relay started since still
has it. The relay gives it to the first request from that Claude that begins a
conversation: a session nothing is known of — no record, no holder, no choice
made for it — whose body carries no answer (`startsConversation`) and is not
bound to an account. A side chat or a fork carries its conversation's turns,
and a continued thread carries only its newest ones and is bound to where the
thread is stored, so none of them takes the choice from the conversation
somebody is about to start. Without the thread left out, a conversation from
before sharing began, typed into while a choice waited, took the choice and
moved on that turn, its thread and cache left behind. The choice then
goes in front as one made in the dropdown does, so an account with no room is
passed over for the ranking. Either way the conversation keeps it: once the
relay reports it taken (`taken` in the status), Graft makes it that
conversation's own assignment, dated when the choice was made, and the row says
when the account had no room for it.

A choice runs out unused after ten minutes (`UsagePoolController.nextWindow`),
and at sleep, since it was made for the next few minutes at the Mac; choosing
again or taking it back ends the one before at once. An ended choice is not
dropped: it is sent again with its end in the past, which the relay will not
give to anything, and Graft lets it go only once the relay has answered a
configuration saying so without listing it as taken (`unspent`). Dropped at
once, a choice taken a second before it ended was forgotten by the relay before
Graft had seen it taken, and its conversation lost the choice. Each choice has
an id of its own because Graft goes on sending one for up to a pass after the
relay has given it away, and the relay must not give it to the conversation
after; the relay forgets it was taken once Graft stops sending it. The pass at
sleep may not reach the relay before the Mac sleeps, so waking makes another.
A conversation begun in between takes the choice, and is given it as its own
like any other. Two limits are known. A scheduled task, or a session
another one starts, begins the way a conversation does, and one begun in that
Claude while a choice waits takes it: only the records say which conversation
the window shows, and they land seconds after the first message has been
answered. And a first request that may not move (`mustStayWithSender`) leaves
the choice for the conversation after it. None of this has run against real
accounts yet.

**A reset the relay ranks by is the service's, never a guess.** A Claude's own
record, `plan-usage-history.json`, has no reset in it: `Graft.usage` works one
out as a week after the last drop it happened to sample, days late at worst.
When that record was newer than the last answer from the usage endpoint it was
shown instead, guess and all, and handed to the relay with the newer time, so
the guess replaced the real reset there until the endpoint was asked again. On
28 November 2026 a Claude just opened read 5 December for a week ending on 29
November, the other read 3 December for the 30th, and an Opus conversation
begun half a minute later started on the wrong one of the two. The figures of
the newer record still stand, but its resets are the ones the service last
named while they are still ahead of the sample (`UsageMonitor.keepingResets`).

**A side chat begins where its conversation is answered.** Asked for on 26
November 2026. A question asked with `/btw` is a session of its own, so the
relay took it for a new conversation and sent it by the rules above, though its
first request carries every turn of the conversation it was asked in: on
another account that reasoning is dropped and none of the cache is found. Its
record names that conversation, but Claude writes the record seconds later,
and a side chat is often one request long; the one measured that day sent it
1.1 seconds after it was created. Its transcript is in place before that: a
copy of the conversation's, then one `derived-from` line under its own id whose
entries with `via` `launch` and `started` its id name the conversation, and
what that one was forked from after it. So the relay, hearing from a session
it holds nothing for whose request carries an answer already, reads the last
four megabytes of `<session>.jsonl` (`PoolLineage`) and takes the first
launcher it can place — answered, handed over by Graft, or moved by hand — as
where this one was answered last. A choice made for the side chat itself still
comes first, and once answered it stays like any conversation. Each one found
is logged as `relay side chat`. A transcript without the line, or one not yet
flushed, leaves the request to the ranking, and the look is taken again until
something has answered. Sessions forked or resumed under a new id carry
`derived-from` lines too, with other `via`s, and are left alone: nothing was
asked of them.

A conversation forked from the app names its source both ways, `fork` and
`launch` with its own id as `started`, and writes that line first, with the
copy of the conversation after it. On 28 November 2026 a fork of an 11
megabyte conversation answered on Claude 2 was sent by the ranking and stayed
with its sender, Claude: its line was at byte 619 and only the last four
megabytes were read. When the end holds no such line and the transcript is
longer than was read, the first 256 kilobytes are read as well.

**A conversation stays with the account that answered it,** whatever its model
and however long it sat, until that account has no room, and then stays
wherever it went. It is keyed by `X-Claude-Code-Session-Id`. Through 2.2.1 it
stayed only while its prompt cache lived there, five minutes or an hour, and
then went wherever the ranking said, so a conversation begun on one account's
allowance drifted to another between turns and a person who had moved it saw it
leave. Its cache and its reasoning are now lost once, when the account runs
out, and not on every move. A choice made in the dropdown goes in front while
that account has room, and is dropped once the conversation has been quiet for
a day. An answer found elsewhere while the holder was only out of reach — a
connection that failed twice, or a 429 naming no limit, which is the service
being busy — moves nothing (`detour`), and the next turn goes back to the
holder.

The relay keeps where each conversation was answered in memory alone, so a
relay started since would send every open conversation back to the ranking.
Graft hands it the last answers the old one reported (`holders` in the
configuration, the newest 256), and the relay's own record wins once it has
one. The relay learns limits from the
`anthropic-ratelimit-unified-*` headers on its own answers — fractions, resets
in Unix seconds — and Graft pushes what the usage endpoint said with every
configuration, so an account not yet asked is not a blank.

**A conversation carrying reasoning stays where the reasoning was written.**
Every request in a conversation carries back the reasoning the model wrote on
earlier turns, and for the models whose reasoning is bound to the account that
wrote it, the service honours those blocks only from that account. From any
other, in both directions, they are dropped without a word: the answer is still
a 200, and nothing reaches Claude Code. Measured by replaying unedited
conversations from both accounts on this machine and counting what the service
put back — input and cache tokens of the real request against `count_tokens` of
the same body with the reasoning taken out: kept on the writing account every
time, dropped on the other twelve times in twelve, and dropped again through
Desktop's own Claude Code resuming the transcript under the other profile. The
binding follows the token, not the body — rewriting `metadata.user_id` to the
borrower's own, or sending none, still drops it — and it follows the block, not
the model reading it, so nothing the relay could edit would save it. A model
measured keeping its reasoning across the move is listed in
`PoolRequest.reasoningTravels`; any other is taken to be bound, since holding one
needlessly costs a little sharing and moving one costs its reasoning.

So a request whose messages hold `thinking` or `redacted_thinking` blocks stays
with the account that last answered that conversation, as every conversation
now does, and moves only when that account has no room — then
stays where it went, so the reasoning is lost once rather than on every turn.
Losing it once costs a few percent more output at low effort and a fifth more
at the highest; losing it every turn costs up to two thirds. A conversation the
relay has not seen answered, from before it last started or with no session id,
stays on the sender's account, where it began, and so does one last answered by
an account no longer lent to it. The account that answered is held under the
name the relay now counts it by: when a Claude's own login lapses and the same
account signed in from the pane lends in its place, the name that answered is
no longer a candidate, and holding it by that name let the conversation go by
the ranking instead, away from an account that still had room. A request with no reasoning in it
and nobody known to have answered it — a new conversation — goes by the
order, which is where sharing spreads the load. A choice from the
dropdown still moves a held conversation: a person asking is the one move, made
on purpose, and the conversation then stays on that account. The relay does not
add the header that would make the service report a drop, since nothing that
cannot change accounts is altered on the way.

**A conversation kept as a thread stays where the thread is.** Claude Code
2.1.317 keeps each conversation as a thread on the service: the first request
says `"thread":{"type":"create"}` and carries everything, and each one after
says `"thread":{"type":"continue","previous_message_id":…}` and carries only
the turns since. The rest is stored with the account that answered, and any
other account answers 404 `thread_not_found`; Claude Code takes that as the
thread having lapsed and sends the whole conversation again as a new one. The
first live run on two accounts found every moved turn refused this way — the
relay took the 404 for a plan that lacked something and sent the request back
where it came from, so a move from the dropdown never stuck, while a lapsed
thread on the sender's own account was recovered as designed. So a continuation
is held like reasoning, whatever the model, and when the dropdown or a full
account does move one, a `thread_not_found` from where it went is handed to
Claude Code rather than sent home: the new thread that follows is created on
the account the conversation moved to, and stays there. Telling that refusal
from any other 404 means reading it, and the service compresses even its
errors for a client that accepts it — a plain 401 comes back as brotli — so the
second live run's moved turns were sent home all the same. A request going to
a borrowed account now asks for `Accept-Encoding: identity`, at first a
continued thread alone; nothing else about the answer changes, and a refusal
still compressed is treated as before. A refusal read and found to be something else leaves its error type on
the `relay passed over` line.

Only the conversation's own turns carry a thread. Claude Code asks for a title
and the like under the same session id with none, often of a smaller model,
and those were overwriting which account the relay remembered for the
conversation — the dropdown named the account that answered the title, and
the next turn was steered there to be refused. Once a session has been seen
with a thread, only an answer to a request with one says where it is.

What comes back decides what happens next, from the status line alone. A 429
marks the account full until the reset it names, or full for one model as
above, and the request goes on to the
next; a 401 on a borrowed login marks that login refused until Graft hands over
another; a 400, 403 or 404 on a borrowed login sends the request home — to the
sender's next attempt, not to the last in line, which with three accounts
ranked lender, sender, lender was the other lender — since
something in it belongs to the sender or the plan lacks it. A sender known to
be full, there only as the last resort or already passed over on this request,
is sure of nothing, so then the next lender is asked before it — except a 404 that
says `thread_not_found` to a continued thread, above, which is read and
delivered; anything else is delivered. Measured: with Claude 2's login swapped for a bogus one, the first
request was refused, retried on Claude's own account, and Claude Code saw only
the answer.

A final limit from a sender already known to be full can hide why the move
failed. In a desktop session two lenders returned a 400 about tool content,
then the sender returned its weekly limit. For that request alone the relay
keeps the first invalid request message mentioning both content and tool.
A later success still wins. Only a confirmed limit on the last-resort sender
gives the caller that message as a 400. A busy service keeps its retry delay.
The relay does not log the message or forward the lender's response headers.

**Some requests never move.** A body naming `"file_id":`, `"container":` or
`"mcp_servers":` refers to an uploaded file, a code execution container or a
connector Anthropic runs, and each belongs to one organization; another account
asked for it answers that it does not exist. A body whose `Content-Encoding`
is not identity cannot be read to find out, so it stays too. Keys are matched
with their closing quote and colon, which JSON never escapes, so the same word
in a prompt does not pin anything — and with the start of a value that makes
them a reference (`"file_id":"`, `"container":"` or `"container":{"id":"`,
`"mcp_servers":[{`), because a connector's tool schema can have a property of
the same name. One does on this machine, a `"container":{"type":"object",…}`,
and every request listing the tools carried it: the third live run found that
pinned each full request to its sender, so the new thread Claude Code sends
after `thread_not_found` went home and a move from the dropdown never landed,
while the short continuations that leave the tools to the thread moved freely.
