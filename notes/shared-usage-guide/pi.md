# Pi

Pi, the coding agent, borrows like the command line under the key `pi`: one
page in the sidebar, listed only where `~/.pi/agent` exists or Pi already draws
on someone, and one list of lenders chosen with the section every borrower's
page uses. Adding an account is what turns it on; there is no switch. It only
borrows. Nothing of Pi's is read until Pi has a lender or its page has been
shown, so a Mac without Pi, or a person who never opens the page, is untouched.

## The route

**Pi is reached through an address, not a proxy.** Pi has no settings file whose
environment every copy reads, so the only thing every Pi on the Mac loads is an
extension in `~/.pi/agent/extensions`, which Pi 1.7.0 loads with no prompt. An
extension cannot make Node trust the relay's authority, since
`NODE_EXTRA_CA_CERTS` is read only as the process starts, but it can move the
`anthropic` provider's base URL. So the add-on points that at the relay's door,
`http://127.0.0.1:47823/pi/<session>/api.anthropic.com`, plain HTTP on loopback.
`registerProvider` merges into the built-in registration and refreshes the
session's model, so the models, the login, pi-anthropic-auth's shaping and each
model's `promptCache` lifetimes stay as they were.

**The service's name in the address is what keeps Pi's threads.** Pi keeps a
conversation on the service as a thread, each request carrying only the turns
since the last answer, only where the base URL contains `api.anthropic.com`
(`getAnthropicCompat`). Until 2 December 2026 the door's address did not, and
every request carried the whole conversation: one reading video frames sent 59
PNGs, 125 MiB, with every tool call. Through the relay a turn took about half a
second per megabyte to upload, a median of 19 s at 10–30 MB and 38 s past
30 MB against 6–7 s direct, until a request passed the service's limit (see
[the relay](relay-lifecycle-and-identity.md#the-relay)). Pi's own switch,
`compat.supportsMessageThreads`, reaches an extension only through the
provider's whole model list, and registering that would freeze Pi's catalogue
for the session. A follow-up needs nothing more of the relay: pi-anthropic-auth
puts its billing block on each one, so it is lent, and it stays with the account
holding the thread as Claude Code's do. One moved elsewhere is answered
`thread_not_found`, and Pi sends the conversation again as a new thread.

**The door is the relay's port taking an origin-form request** whose path starts
with `/pi/` (`PiDoor`). The prefix, the session and the service's name after it
come off, Host becomes the service's, and the request goes through the same
exchange as a tunnelled one. The session in
the path is Pi's own session id: Pi's requests carry no session header the way
Claude Code's do, and without one a conversation could not stay with the
account that answered it. Only `127.0.0.1:<port>` or `localhost:<port>` is taken
as Host, because a web page that pointed a name of its own at loopback sends
that name instead; the session is 1–64 letters, digits or dashes. Anything else
at the door gets a 404 and nothing is sent.

**Only a request pi-anthropic-auth shaped is lent.** The service takes a
subscription login's request only with the billing block that
`@gotgenes/pi-anthropic-auth` adds, so a body without
`x-anthropic-billing-header:` goes out under Pi's own login and nobody else's.
Graft does no shaping of its own: the add-on acts only where
pi-anthropic-auth's `anthropic-auth:status` command exists, and Graft places it
only where Pi's settings list the package, by name, pinned in an object, or
from git. A copy installed only in one project's `.pi/settings.json` is not
seen, and the page asks for the global one.

## Who is asking

**Pi is known by the SHA-256 of its access token,** read from
`~/.pi/agent/auth.json` (`anthropic`, type `oauth`) on each pass, so the relay
makes no lookups of its own. At Pi's door only that digest identifies the
borrower: Pi and a saved account can hold the very same token but have
different lenders. Any other login passes through without borrowing.
Tunnel requests still use the ordinary member lookup. The file names no account, so Graft asks
`/api/oauth/profile` once per token, only while Pi borrows or once the page has
been shown, for the "Signed in as" line and to mark a lender that is Pi's own
account. A file caught mid-write is ignored for up to ten minutes, as a
Claude's config is (`steady`).

**Pi renews its token about every eight hours,** and until Graft's next pass,
thirty seconds at most, the relay does not know the new one, so those requests
go out under Pi's own login. A Pi whose own account is full can see one 429 in
that window and retry. Teaching the relay to learn the new token itself was
left out as not worth the code.

## The add-on

**`Sources/Pi/claude-graft.ts` is the only file of Pi's Graft writes,** copied
to `~/.pi/agent/extensions/claude-graft.ts` while Pi borrows and the package is
listed (`UsagePoolController.settlePi`). It is written only when it differs, by
renaming a whole file over the old one, so a Pi starting never loads half of
one. It comes out when Pi stops borrowing, when pi-anthropic-auth is gone, when
Graft's bundle has lost its copy or the folder cannot be written (the page then
says Not shared, and a copy left in place would contradict it), and on
`graft-launch --stop-sharing`.

Only a regular file beginning with `// Claude Graft for Pi.` belongs to
Graft. Both platforms leave a link at that name alone even if its target
has the marker. If the marker was lost, move the unrecognized copy aside
before reinstalling so a personal extension cannot be replaced by mistake.

**It asks the relay before Pi sends it anything,** over the control socket
rather than the port: the socket's folder is this user's alone, while a program
that took the port while the relay was gone would be handed Pi's login. It asks
whether the relay takes Pi at all (`PoolStatus.pi`), since a relay from an
earlier build answers the door with a 400. A base URL the person set
themselves, anything but the service or the door, is left alone.

**A new add-on goes in only beside a relay from the same build.** After an
update, while the keychain is shut, Graft keeps the relay from before (see
[the relay](relay-lifecycle-and-identity.md#the-relay)), and a relay from
before 2 December 2026 sends the service's name after the session on as part
of the path, which the service answers with a 404. Until that relay is
replaced, Pi's folder is left as it was (`settlePi`, `otherBuild`): an add-on
already there goes on working with the relay it came with, and where there was
none Pi goes to the service. The other way round needs nothing, since a relay
reads the address an earlier add-on sends, so a Pi still running one is lent as
before, without threads, until it starts again.

**Reinstall Add-on, on the Pi page, takes Pi's copy out and runs a pass,** which
puts this build's back, or nothing while a relay from another build is kept. It
is for a copy something else has spoiled: a pass already rewrites one whose
bytes differ, but only on its next turn, and never one whose bytes match. A Pi
already running keeps the copy it loaded until it starts again or runs
`/reload`. The row shows only while Pi draws on someone and has
pi-anthropic-auth, without which a pass takes the add-on out.

**A session keeps the address it started with,** so the add-on also wraps
`fetch` once per process: a request bound for the door while the relay does not
answer goes to the service directly. Concurrent requests share an outstanding
probe. Each later request checks again because the relay may have quit;
measured on 2 December 2026, a check takes half a millisecond at the median and
reads a 13 KB answer. The valve is kept under a name that changes whenever the
address it rewrites does, so a `/reload` across such a change puts the new one
in front of the old, which still asks once more per request. The wrappers of
pi-anthropic-auth and pi-cold-compact compose with it in either order.

**Quitting Graft leaves the add-on in,** unlike the command line's lines. A Pi
started after a restart, with no relay, asks the socket, finds nobody and goes
to the service as if Graft were not there; one left by a Graft dragged to the
Trash does the same.

## Conversations

**A Pi conversation is recorded under Pi's session id, from `pi`,** and listed
under Pi in the conversations bar, beside Desktop and CLI, where its chip moves
it like any other. The Pi choice is there only while Pi draws on someone or has
a conversation listed, so the bar of a Mac without Pi is as it was.

**A row is named as Pi's own `/resume` list names it:** the latest
`session_info` entry's name, an empty one taking it back, or else the first user
message's text on one line. Both come from the session's file,
`<time>_<session>.jsonl` in a folder of `~/.pi/agent/sessions` named after
where Pi ran (`PiHarness.SessionTitle`). Pi only appends to it, so each read
starts where the last stopped and leaves a half-written last line for the next.
A conversation's file is looked for every five seconds in its first two minutes
and once a minute after that, and read only when it changes. One whose file was
read and has gone was deleted from Pi's `/resume` list, and leaves the bar. A
`sessionDir` in Pi's own settings is followed when it names a folder outright;
one relative to where Pi runs, one in a project's settings or `--session-dir`
belongs to one Pi alone, and its conversations go untitled.

## pi-cold-compact and pi-cache-keeper

**Its label leaves the request lendable.** pi-cold-compact's `label` rewrites
`cc_entrypoint=sdk-*` inside the billing block, which keeps
`x-anthropic-billing-header:`, so the relay still lends it.

**A cold compaction stays in its conversation, on its account.** Pi finds
both the session model and the summary model through the model registry.
Both reach the relay with the same session id. Changing the base URL leaves
the model's `promptCache` expiry rule alone.

From 0.4.0, pi-cold-compact handles summaries itself. The check loads it
alone with `coldCompact.fallbackModel`. From 0.5.0, Pi displays the result.
The add-on records the session and the model in `cold-compact.jsonl`.
Earlier versions can run with pi-cache-keeper, whose 0.11 series reads
`cacheKeeper.fallbackCompactionModel`. From 0.12.0 that setting is ignored
and Pi uses the session model when the cache has expired.

**A conversation the relay moves starts cold on its new account.** When the
account answering it runs out of room, the next request writes the whole cache
again there, though pi-cold-compact counts it as warm.

## Testing

The suite checks what Graft reads of Pi, conversation names included, what it
writes there, and `PiDoor`'s parsing. `./test-relay.sh` drives the door:
lending, the shaping guard, the Host and session checks, the address naming the
service, the refusal of a request over the service's limit, and a conversation
that stays on the account that answered it when the order changes, thread
follow-ups included, moves only once that account is full, and stays where it
went even after the first has room again. Given a relay that ignores the session
in the address, those last checks fail. `./test-pi.sh` runs the
Pi on the Mac, with whichever of pi-anthropic-auth, pi-cold-compact and
pi-cache-keeper it has, through a test relay to a stand-in, on a scratch folder
with a made-up login. It checks the lent answer and the follow-up. Pi 1.5.1
introduced message threads for the Anthropic provider. Earlier versions send
the previous reply again, while a thread continues with just the new turn.
The other checks cover the label, the summary saved in the scratch session,
which model answered each request, the account that answered both, a new
session and the way to the service once the relay is gone. The signed-in run
is [`Tests/manual/pi.md`](../../Tests/manual/pi.md).
