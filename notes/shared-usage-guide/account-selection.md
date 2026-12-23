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

**A weekly target is a preference, not another refusal.** The setting
belongs to a login and organisation. At 50–98% used, defer that account
until after the other eligible accounts. The default of 99% removes the
override. If nobody else can answer, the normal hard limits still decide.
A partial reading does not clear another window. The saved usage and last
answer on a lender's row are for display, never permission to lend.

Unless [it is turned off](own-account-off.md), and whatever its rank, the
sender's account is also the last attempt, asked a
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

**Return to the preferred account** is off by default and only applies to
an explicit order. For an ongoing conversation it places that order before
the last answer, but after a manual conversation choice. A reset changes
the next request, never one already sent. A first side-chat turn still
uses its parent’s account. An unseen request carrying bound reasoning
stays with its sender, and requests tied to uploaded files never move.
See [conversation routing](conversation-routing.md) for the trade-offs.

A long conversation that changes accounts [is compacted
first](compact-before-moving.md) once a model is chosen for it beside this
switch.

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

## Related rules

See [conversation routing](conversation-routing.md) for side chats, manual
choices, reasoning, threads and requests that cannot switch accounts.
