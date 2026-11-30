# Claude Code CLI

Claude Code run outside Claude — in a terminal, an editor, or an app that
starts it such as T3 Code — borrows like a Claude under the key `cli`. It has no
profile: every such copy on the Mac reads one login and one settings file, so it
is one page in the sidebar and one list of lenders, chosen with the section a
Claude's page uses, pane sign-ins included. It only borrows; its token is never
sent to the relay, so it lends to nobody. The order its lenders are tried in is
the one every borrower shares, so the page names which of the two orders is in
force and opens the Accounts page to change it rather than keeping one of its own.

## The route

**The lines go into the `env` block of `~/.claude/settings.json`.** They are the
two a Claude's Code tab gets, `HTTPS_PROXY` and `NODE_EXTRA_CA_CERTS`, with the
same values, and every Claude Code that is not Desktop's reads that file as it
starts. Read from Claude Code 2.1.332's own code on 29 November 2026: it takes
`NODE_EXTRA_CA_CERTS` from settings unless the process started with one, and
skips it only where a host manages the provider and the entry point is not
Desktop's; the variables a host-managed session drops from settings never
include a proxy; and it hands its settings environment to the programs it
starts. T3 Code (Beta) runs the Agent SDK 0.3.321, which passes
`--setting-sources` only when an app names some, and T3 Code names none for its
sessions, so user settings load there as in a terminal. It starts the `claude`
its Providers page names, by default the one on the login shell's `PATH`, which
a native install's `~/.local/bin` need not be on; the SDK's
`claude-agent-sdk-darwin-arm64/claude` is named like every other copy. An
address was ruled out for the reasons
[Reaching Claude Code](../shared-usage.md#reaching-claude-code) gives.

**Desktop's Code tab reads the same file,** in every profile. With the lines in,
a session in a Claude that shares nothing reaches the relay too: it is Claude
Code below Claude's bundle, so its connection is opened; it trusts the
authority through the same settings line; and its bearer is nobody's, so its
requests pass through untouched. That is the case to watch on a test machine,
because a failure there is a Code tab that cannot reach the service at all, in a
profile that never asked to share.

**The edit leaves the file as it found it, the lines aside.** Claude Code writes
this file too, so `CommandLineEnvironment` parses it into an order-keeping tree
and changes only `env`: every other member keeps its place and its own text,
escapes and number spellings included, and the whole is laid out the way
`JSON.stringify(_, null, 2)` lays it out, which is how Claude Code writes it. An
`env` left empty goes; a missing one is added at the end, and a missing
`~/.claude` is made. A file the strict system parser refuses, comments
included, or one whose `env` is not an object, is never rewritten, and neither
is one that changed between the read and the rename. A settings file kept as a
link into a dotfiles folder is written through the link, so it stays one, and
keeps its permissions.

**A value of the person's own wins.** Names are matched without regard to case,
so `https_proxy` counts. Either name holding anything but Graft's exact value is
a conflict: the lines never go in beside it, a line of Graft's already there
comes out, and the page says which name is set.

## When the lines are in

**Only while the relay answers and the command line draws on someone.** A
Claude Code pointed at a port nothing answers on cannot reach the service at
all, so losing sharing is the cheaper mistake. Every pass settles them
(`UsagePoolController.settleCommandLine`): out when no lender is left, out the
moment the relay stops answering, while the page says Starting, and in again
once it answers.

**Graft quitting takes them out** (`applicationWillTerminate`). The relay
outlives Graft but not a restart, and lines left in would point every terminal
at nothing after a reboot without Open at Login. They go back in at the next
launch once the relay answers; a crash followed by a reboot still leaves that
hole until Graft runs again. `graft-launch --stop-sharing` and the relay, once
its own executable is missing, take them out as well.

**A session already running keeps the proxy it read,** so taking the lines out
does not let the relay go. Each removal that writes the file notes when, in
`pool/command-line.json`, and Graft and the relay keep the relay wanted while a
Claude Code started before then is still running — judged by process start time
(`PoolPeer.claudeCodeStarted(before:)`) — and forget the note once none is.
Whether the lines are held is read before the relay is told anything, because
telling it nothing is wanted asks it to quit.

## Opening connections

**What Claude Code starts is passed through under a terminal as under Claude.**
Below Claude's bundle the rule is unchanged. Under a Claude Code a terminal or
an app started, `PoolPeer.isOpened` opens a connection only when the program
holding it is that Claude Code, since a `curl` or a Python client it started
inherits the proxy without the authority. Claude Code is known by path: an
executable named `claude`, or one named after its version in the native
installer's `claude/versions` folder. Anything traced to neither is opened as
before.

**A Claude Code started with a certificate of its own takes none from its
settings,** and would refuse the relay's. The relay reads the environment that
process started with from the kernel (`KERN_PROCARGS2`) and passes it through
unopened when its `NODE_EXTRA_CA_CERTS` names another file. What a program sets
once running is not in that table, which suits: only a variable it was started
with stops the settings line.

## Who is asking

**The relay knows the command line by its token's digest.** Claude Code keeps
its login in the keychain item `Claude Code-credentials` and reaches it through
`/usr/bin/security`, so the item trusts that binary, and Graft reading it the
same way is as silent as Claude Code's own read, where Security.framework would
put up the keychain dialog. The read is skipped while the keychain is locked,
since unlocking it asks for the password, is given five seconds, and runs at
most every 25 seconds, but on every pass from two minutes before the token
expires to a minute after; one that fails keeps the last token found for ten
minutes. Only the digest is kept.

**Where the keychain has no item, the login is in `~/.claude/.credentials.json`.**
Claude Code writes that file when the keychain refuses the login, as it does
when signed in over SSH, and reads it only when the keychain holds no item
(exit status 44); Graft reads in the same order, so a stale file beside a live
item is never taken for the login. Without the file, exit 44 is signed out. A
test Mac signed in over SSH on 29 November 2026 showed the cost of missing it:
the page said Sharing and the terminal's requests reached the relay, but with no
digest to know them by they went out on the command line's own account and
showed in no list. The file does not last: a Claude Code started in the desktop
session moves the login into the keychain and deletes it. There Claude's own
Code tab did so at its first session; Graft went on knowing the command line,
and a `claude` run over SSH afterwards found no login.

The account, address and organization come from `oauthAccount` in
`~/.claude.json`. The command line's own five-hour and weekly figures come from
a Claude on the same account, else a pane sign-in on it, else what the relay
last heard.

## The conversations item

Speech bubbles at the end of Graft's own item, past a hairline, show while Show
Conversations in Menu Bar is on and anything lends; a click on them opens the
conversations and a click anywhere else the dropdown, and assistive clients
find Show Conversations among the item's actions. Until 30 November 2026 they
were a second `NSStatusItem`, which macOS put at the far end of the status
items with other apps' between the two, and the owner asked for one item. The
list shows what the relay carried in the last day, newest first, under All,
Desktop, CLI or Pi ([pi.md](pi.md)), each row with its Claude, the command line
or Pi, the account answering it, and a menu of its Claude's own accounts: a
conversation moves only within what its Claude draws on, from its next request.
While the bubbles are reachable the dropdown leaves out its Shared chats
section, and with it that section's Next conversation row; the list has one
above it for the Claude in front, one for the command line and one for Pi, each
with the accounts it draws on ([account-selection.md](account-selection.md)).
The Claude in front is `FrontmostClaude`'s, which keeps the last Claude while
Graft is in front and has none while a terminal is, so a terminal in front
leaves the command line's row alone.

A command line session that left no transcript is not listed. T3 Code names
each thread with a second call run with persistence off, and listed, that call
was an untitled row beside every thread. A transcript is written a few seconds
after the relay sees the first call, and a miss is looked for again only once a
minute, so a conversation just begun stayed off the list for that minute. One
the relay saw begin is now waited for: for its first two minutes Claude Code's
projects folder is watched for a file of its name (`TranscriptWatch`, file
events, matched by name alone), and the watch stops once nothing is awaited,
since every turn of every conversation writes there. The refresh button in the
list's header looks for every missing transcript at once. Each row pairs its title with the time
and its Claude with the chip, so a long account name never cuts the title short.

## Limits

Claude Code run by `node` from npm is not known by path, so it is opened as
before, and a program it starts that calls the service fails the certificate
check. A command line given its own `CLAUDE_CONFIG_DIR` reads other settings and
another login, and is not covered. A proxy set in the shell may win over the
settings line, and that command line is then not shared. Command line
conversations do not count toward the bar's figure for accounts spent. Claude
Code can move parts of a large login into encrypted
`Claude Code-credentials-overflow-…` items; Graft reads only the main item, so a
token moved there is not found.

## Checking it

It was written from Claude Code 2.1.332 and T3 Code (Beta) as installed. On 29
November 2026 it built, and passed the suite, the relay suite and the layout
suite in both languages, from a commit on a macOS 27 test Mac. The suite covers
the settings edits, the relay's reading of programs, the login parser and the
settle states, and `Tests/relay.py` gives its relays scratch settings with
`--command-line-settings`, so a run never edits the real file. The layout suite
opens the page and hosts the conversations item with a chat from Claude and two
from the command line, one with a title long enough to meet its chip.

The signed-in case,
[`Tests/manual/claude-code-cli.md`](../../Tests/manual/claude-code-cli.md),
passed the same day on that Mac with T3 Code 0.1.11. A terminal `claude` was
answered by the lending Claude and, moved, by its own account from the next
message; Claude's own Code tab kept working with the lines in; a T3 Code thread
was answered and listed under CLI; quitting put the file back as it was while
running sessions still answered; and with the lender removed the relay left
within seconds. Test A could not be set up for want of disk space, so a Code tab
in a profile that shares nothing is still to be seen.
