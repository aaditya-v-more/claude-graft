# A Claude whose own account is off

[Back to shared-usage.md](../shared-usage.md)

**Use own account** under Shared usage leaves a Claude's Claude Code to the
accounts it draws on. Asked for by the owner on 22 December 2026: chats,
artifacts and connectors stay with the account signed in there, and only the
others' allowance answers the model. It is on unless turned off, belongs to the
one Claude, the command line or Pi it was turned off for, and is kept in
`ownOff` in `usage-sharing.json`. It is offered only beside an account to draw
on; when the last of those goes, the entry goes too and the own account answers
again.

**Off means never, not last.** The own account leaves the plan altogether,
whatever the order, a target, a choice for the conversation or the last answer
say, and it does not stand in when the others are full: the allowance somebody
is keeping is the one a busy day would spend first. Another sign-in to the same
account is no way round it, being counted as that account. A choice of it for
one conversation is kept and applies again once it is turned on; one waiting
for the next conversation ends at once.

**With every account full, one is still asked** (`PoolPolicy.soonest`): the one
with room again first, so that its 429 reaches Claude Code with the reset time
it shows. One that said no to this model alone names no such time, so it is
asked only when it is all there is.

**What the last account says is delivered, except about its login.** Claude
Code acts on a refusal's words: `prompt is too long: N tokens > M` is how it
learns to compact, and it lowers `max_tokens` from another. With the own
account on, that account is asked last and says the same itself, so a lent
account's text is never needed; here there is no other. A 401 or 403 is held
back, because Claude Code answers either with "Please run /login", which would
sign in again an account that was never asked.

**With nobody left the relay answers itself:** a 400 `invalid_request_error`
saying that none of the accounts can answer and that Use own account is off.
A 400 is the refusal Claude Code shows as written and does not send again; a
429 with no limits in it reads as a busy server, and a 5xx is retried for
minutes. The page says the same in advance once every account listed needs
attention.

**What still goes to the own account.** Everything that never moves: the Chat
tab, a request naming an uploaded file, a container or a server-side connector,
an encoded body, and a request from Pi without its billing line. Start Session
and Auto-start too, since Graft sends those itself to open that account's own
window. And everything while nothing is shared: a Claude not reopened since
sharing began, or a relay that Graft has not yet told whose login a request
carries, as just after a restart or while the keychain is shut.

**Turned off in the middle of a conversation,** a thread stored with the own
account is asked for at the next one, which answers `thread_not_found`, and
Claude Code sends the conversation again there. The cache and any reasoning
bound to the own account are lost, once.

On Windows a deleted Claude used to stay in the lists that named it and was
shown by its id. It is taken out now, as on the Mac: left as the last account
listed it would have kept the switch off for a Claude nobody could answer.

`./test-relay.sh` and `RelayRoutingTests` run all of this against the stand-in
service. It has not run against real accounts:
[the case](../../Tests/manual/own-account-off.md) does that.
