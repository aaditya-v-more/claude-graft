# Dropdown and foreground tracking

[Back to shared-usage.md](../shared-usage.md)

## The dropdown

**The dropdown lists every account once unless told otherwise,** and by Claude
on the switch above the list (`usageByAccount`, on unless turned off). The
switch shows only while something is shared: with nothing lent the two are the
same list. By Claude was the default for a day, on the reasoning that the
question asked is what the Claude in use has left; the owner, using it, asked
for the list of accounts back as the default (26 November 2026), since the
same account repeated under each Claude made the list long before it said
anything new.

By Claude, each Claude is a line with its name, Start Session and Open
(`ClaudeHeading`), and under it come its own account and then the accounts it
draws on (`drawnOn(by:)`, its `members` without itself), every one the same
row (`ClaudeAccountRow`). The first version drew the Claude's own account as
the old tall row and the lent ones as short rows under it, and the owner's
first look at it was that three accounts in one list should look the same. An
account lent to two Claudes is listed under both. Start Session is on the
Claude's line and starts its own account; a button on every row was asked to
go, so an account with no Claude of its own is started from the list by
account or from Accounts.

**Both lists draw an account the same way,** in three lines: who it is, its
windows three abreast (`UsageMeters`, each a `UsageMeter` with the figure over
the bar and the reset under it), then Auto-start, when the figure was taken
and the refresh (`AccountFoot`). The meters are always thirds, so a week
stands under the week above it on an account without the other two. One bar
to a line with eleven-point text was five lines an account, hard to read and
mostly empty at the right. The list's scroll bar is forced to the overlay kind
(`OverlayScroller`): with a mouse attached macOS gave it a gutter of its own.

A Claude's line carries its icon in both lists, beside the dot that says it is
running. A name too long to share the line with Start Session and Open takes a
line of its own with the buttons under it, cut in the middle if it is longer
than the row; a plan beside it is never squeezed. In Russian the two buttons
leave a name about nine letters, so "Claude 2" still shares the line there.

Auto-start goes by the account, not by the row (`autoStartKey`): an account
that is also a Claude here uses that Claude's switch, so turning it under one
Claude turns it under every other, and in Shared usage. A lent account's row
is identified as `dropdown.<Claude's folder>.<lender>.<control>`, the lender
being a signed-in account's saved id or another Claude's folder; the Claude's
own keeps `dropdown.<Claude's folder>.<control>`, as in the list by account.

**The dropdown lists what the relay carried.** The relay keeps the
conversations it has seen by `X-Claude-Code-Session-Id`, which is the
`cliSessionId` a record names, so a title comes from that record or, before one
exists, from the title line in the transcript. Listed are conversations from a
Claude with something to borrow, active in the last half hour and not put away,
the Claude in front first and five at most.

That list lives in the relay's memory and nowhere else, so a relay replaced by
an update starts it empty. The live run on 9 November saw the conversation on
screen go from ringed to named alone the moment the new relay took over; its
next message through the new one brings the ring back. The choices made from
the dropdown are not lost with it, since Graft keeps them in
`usage-sharing.json` and configures the new relay with them. Handing the list
over was weighed and left: it is lost once per update, for one message.

**The figure in the bar is the answering account's.** It used to be the Claude
in front's own, whoever answered, and with no Claude named the tightest window
among the Claudes alone. So a Claude drawing on an account signed in through
Graft showed its own untouched figure while that account ran down unseen, and
such an account never reached the bar at all, only its tooltip. Now, beside a
Claude in front, the figure belongs to the account answering the conversation
on its screen — the one the strip lights, found among that Claude's own names
for its accounts by `UsagePoolController.answering`, since the relay may know
an account by another name — and it is that Claude's own until something says
who answers. With no Claude named, accounts signed in here are weighed beside
the Claudes (`accountsWeighed`). A Claude is open while it runs; an account
with no Claude is open while it answers a conversation heard from in the last
half hour, in a Claude that is running (`spent`), so one sitting full and
answering nothing does not shout over the account in use. The spoken title says
the Claude's name before a figure that is another account's, and the tooltip
names an account that is also a Claude here once.

**Which Claude is in front is `FrontmostClaude`'s answer,** the one the status
item draws. Matching a Claude to its profile costs a `ps`, and the list used to
run its own on every activation beside the one the status item was already
paying for. Its answer is also the right one for a dropdown: Graft coming
forward leaves it where it was, so opening the dropdown keeps the Claude the
person was just using at the top.

**The conversation on screen runs across the menu bar** for as long as it is
there: its title and the account answering it, and a right click on the item
moves it with the same choices as its row. How it is drawn, what it costs and
the switch that turns it off are in [the text in the menu bar](menu-bar-text.md).
Until 2.0.1 it was only a conversation that had just begun, for its first two
minutes, and a person who switched chats saw the bar go on naming one no longer
in front, or "New session" for a test chat begun minutes earlier.

While an account waits for the next conversation in the Claude in front
([account-selection.md](account-selection.md)), the bar is about that one in
the conversation's place: the text says "Next: Claude 2", the strip lights that
account and the figure is its own, because whoever chose it is about to leave
the conversation on screen for a new one. The spoken title names it once, with
the text, and the strip's words say only who is drawn on. The right click offers the same accounts
under "Start the next conversation in", each with its five-hour figure, the
time the choice waits until, and Automatic to take it back; the dropdown has
the same as a row of its own under Claude Code, with a button that takes it
back, which goes with that section to the conversations item while that item
can be reached ([command-line.md](command-line.md)). Both are there whether or not a conversation is on screen, so the right
click opens a menu over any Claude that draws on another account, and over one
that draws on nobody it still opens the dropdown. The menu reads the
conversation afresh rather than the bar's copy of it, which is kept while its
words stay the same: choosing the account already answering changes no words,
and the menu went on ticking Automatic.

Which conversation is on screen is Claude's word alone. It writes
`lastFocusedAt`, in milliseconds, into a conversation's record the moment its
window switches to it, so the bar names the conversation the front Claude's
store focused last. One the relay has not carried — an old chat opened to read,
which has sent nothing since sharing began — is named by its record's title
alone, with nothing lit and no account beside it, since none has answered it.
The first 2.0.1 candidate named nothing there, and on a machine whose chats
mostly began before 2.0 the text went whenever one of them was opened. Keeping
the conversation before instead would have named the one thing certain not to
be on screen.
One the relay did carry is left to its row, which an archived or deleted one
has already left; named from its record, it would be back on the bar. A Claude
whose records say nothing of focus falls back on the
conversation typed into last, `promptedAt`: a turn on a conversation's thread
whose last user message is not a tool's answer. A lone message with no thread
does not count, because the title Claude Code asks for beside a conversation is
exactly that, and a first message is marked by `startedAt` anyway, set only
when the first request the relay sees for a session carries no answer — a relay
restarted part way through sees every conversation for the first time. Each
change of conversation is logged as `menu.chat`, with the first eight
characters of its session, whether an account was chosen for it and whether
the relay carried it, so a run can be checked against what was on screen.

A new chat is the one wait the bar cannot shorten. Claude's first record of it
lands about three seconds after its first message and already carries its
title, so there is no "New chat" stage to show, and until it lands the bar goes
on naming the chat before. The relay sees that first message at once, but a
conversation beginning is not always the one on screen: a scheduled task, or a
session another one started, begins the same way, and only the records say
which conversation the window shows. The second live run timed it: each new
chat's name was on the bar within a tenth of a second of Claude's first record.

**A side chat's focus is the conversation's it was asked beside.** A question
asked with `/btw` is a session of its own, with its own record, and Claude
shows it in a pane of the conversation it was asked in. Bringing that
conversation on screen focuses both records within a few seconds, in either
order: on 26 November the bar named a conversation for half a second and then
its side chat, with the account answering the side chat beside it, and stayed
there. Such a record says so in `spawnedFrom`, with `btw` true and the
`sessionId` of the record it was asked in, which is that record's file name and
not its `cliSessionId`. So its focus counts for that conversation and never for
itself, unless that conversation's record is gone. A session another one
started carries `spawnedFrom` too, without `btw`, and is a conversation of its
own in the sidebar. The side chat keeps its row in the dropdown, where it can
still be moved.

**A focus belongs to the store it turned up in first.** Claudes that share
chats each keep a mirrored folder, and the mirror copies a changed record
across with its `lastFocusedAt`. Read as the second store's own, the copy made
the conversation on one Claude's screen the newest focus in the other's, and
once old chats were named from their records, the other Claude's bar would
have named it too. So each focus, a session and the moment it was focused, is
held against the stores that had it when it was first seen, and a Claude's
focus is the newest of its own. On the first pass after Graft starts every
store holding a focus owns it, as every store did before; a copy made after
that is told apart. The mirror can also write the other Claude's copy of a
record over this one's, and an older focus with it. The focus this store had
then stays the word, as for a deleted record, since this Claude still shows
that conversation.

Following the screen costs a look at each record's modification date while
anything is shared, with a record parsed again only when it changed and a missing
transcript looked for once a minute; a full pass reads logins as well, which is
why that one waits half a minute. The look ran every two seconds, and a switch
took up to four to reach the bar: Claude writes the record about a second after
its window changes conversation, and the look could come two seconds after
that. `StoreWatch` now has FSEvents say when a store changes, a tenth of a
second after it does, which leaves Claude's own second as the wait. It leaves
out Graft's own writes, since the sweep files records and the mirror copies
them and neither says what is on screen; the suite wakes it with `touch` for
that reason. A look woken while another is under way runs as soon as that one
ends, and the two-second look stays for the relay's news, which no file
carries. The timer, not a look, decides which stores are watched, because the
watch itself wakes a look and must not be torn down from inside its own call.

The walk dates each
record with one `lstat` on a string path (`Graft.modificationDate(atPath:)`),
since `attributesOfItem` builds a dictionary of every attribute: over the 699
records here it took 20 ms a look against 2.5, and the walk was close to a
third of the samples in a profile of the running app. Neither follows a link.
