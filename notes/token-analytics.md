# Token analytics

What the Analytics page counts, where its figures come from, whose account
each conversation goes under and what the API price stands for. Read this
before changing `TokenUsage.swift` or `TokenUsageView.swift`.

## Where the tokens come from

Claude Code writes the `usage` of every answer into the transcript of its
session, `~/.claude/projects/<encoded cwd>/<session>.jsonl`, and a subagent's
into `<session>/subagents/agent-*.jsonl`, whose lines carry the parent's
session id. Every copy of Claude Code on the machine writes there, the ones
inside profiles included, so one walk covers the Code tab of every Claude and
Claude Code in a terminal. The Chat tab keeps nothing on the machine and is not
counted; the page says so rather than implying a total.

This is how the token tools people already use work (ccusage, and the menu
bar apps built on the same reading), so the figures can be checked against
theirs. OpenUsage, the other one usually named, reads nothing local: it shows
the plan's limits from the service, which Graft already does in the menu bar.

## Counting each answer once

Measured on the development machine on 29 November 2026, over 400
transcripts: 65,058 lines carried a usage, and they were 22,334 answers.
Claude Code writes an answer once per content block — the reasoning, the text,
each tool call — and every one of those lines repeats the usage. The copies
do not always agree: in 1,788 answers the early lines carried an output of a
few tokens and only the last the real figure, 6 against 1,220 in one of them.
ccusage keeps the first copy of each and undercounts those, which is an open
issue there; the page keeps the copy with the largest output
(`TokenTranscript.keep`).

4,818 of the answers were in more than one transcript. A fork, a side chat or
a resumed session starts with a copy of the conversation so far, ids and usage
included, so counting per transcript would have counted a fifth of the
answers twice. The key is the message id and the request id together, hashed,
and it is matched across every transcript (`TokenLedger.answers`). A copy
that is the same everywhere stays with the transcript that was there first,
which is the one it was written in. The copies also keep the entrypoint of
whatever wrote the original, so a conversation forked or resumed in a terminal
starts with lines that say `claude-desktop`; each answer is attributed by its
own line's entrypoint, never by the file's first.

## Reading it all

The same machine had 1,067 transcripts, 4.7 GB, of which the 185,000 lines
carrying a usage were 695 MB. The reader looks for `"usage":{` with `memmem`
rather than splitting every file into lines, and parses only the lines it
lands in; a user line that quotes a subagent's usage is parsed and dropped, since
only an `assistant` line is an answer. What it found is kept in
`~/Library/Caches/graft.claude-graft/token-usage.json` with how far each
file was read, always at the end of a line, so later readings parse only what
was appended. Transcripts only grow; one that shrank was written again and is
read from the start. A line still being written is left for the next reading.

Timestamps are read by hand rather than with `ISO8601DateFormatter`, which
took 33 µs a line in a mac3 VM, seven parts in ten of the whole reading. With
that, 150,000 usage lines of 3.5 KB each (854 MB in 500 transcripts) took
2.1 s to read the first time with the files already in memory and about 5 s
from the VM's disk, against 8.6 s before; parsing the JSON is most of what is
left. A gigabyte with almost no answers in it took 0.8 s warm and 9 s cold,
all of it disk. Opening the page after a relaunch reads the cache alone,
0.07 s. The development machine's 185,000 usage lines come to roughly 3 s
of parsing plus the disk.

## Whose account

A transcript does not say who paid. The `ownerAccountUuid` on its
`bridge-session` line is the command line's login whichever Claude did the
talking ([session records](session-records.md)), so it is never used. The
account comes from what Graft knows, in this order (`TokenAttribution.account`):

1. A session whose entrypoint is `claude-desktop-3p` came from a Claude set up
   for another provider and belongs to no account.
2. A conversation shared usage answered goes under the account that answered
   it last: the relay's `servedBy`, or `holders` in `usage-sharing.json`. That
   file keeps only the newest 256, so the cache remembers every holder it has
   seen. A conversation that moved part way, because its account ran out, is
   counted wholly under the second.
3. Otherwise the account folder its record sits in,
   `claude-code-sessions/<account>/<org>/local_*.json`, and the same for the
   sessions a record lists in `priorCliSessionIds`. A profile writes records
   only under its own account. A grafted Claude writes none, and the sweep
   files them under the command line's account, so a grafted Claude's own
   conversations are counted there: a known gap, not yet worth a ledger of its
   own.
4. Any other entrypoint — `cli`, the SDKs, front ends that run Claude Code —
   pays with the command line's login, `oauthAccount` in `~/.claude.json`.
5. What none of these places is listed as not matched, never guessed at.

On the development machine that placed 421 of the 595 transcripts with answers
by record, 62 by holder and 46 by entrypoint, and left 66 unmatched, 65 MB of
the 2.5 GB those transcripts held.

Accounts are rows by uuid, so two Claudes on one account share a row, named
after both: they are one allowance.

## The API price

`TokenPricing.table` holds Anthropic's published API rates as of November 2026,
written into the app rather than fetched: nothing on the page goes out. Cache
writes are 1.25× the input rate for five minutes and 2× for an hour; reads
have a rate of their own per model, a tenth of input on most and less on the
newest. Fast mode doubles the rate on the models that list a fast price, and
Haiku 5.5 costs five times as much once a prompt passes 100K tokens. Left out:
the long-context rate older Sonnets charged past 200K, web search fees and
batch discounts. A model from another provider is counted and not priced, and
the page says how many tokens that leaves out.

When Anthropic's prices change, change the table and `asOf` with them. The
figure is what the same tokens would cost on the API, never what a plan
charged, and the page says that too.

## What has been seen working

On mac3 (macOS 27.2, arm64), 30 November 2026, on main at `3514dcc` with the
page added: the suite passed 1,919 of 1,919 and the layout check 4,348 of
4,348 in English and Russian, light and dark, with the page drawn from a
sample of four answers: one on the signed-in account, one on a lent account
by holder, one on a second Claude by its record and one matched to none.
The figures on the page have been checked against the transcripts only on
the development machine, by a reading outside the app; the app itself has not
yet shown them from a real machine's own history.
