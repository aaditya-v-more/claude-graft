# Projects and search across accounts

How the Projects and Search Chats panes reach claude.ai, what they read on this
Mac, and how the requests were found. Read this before changing `Projects.swift`,
`ProjectCenter.swift` or `ProjectsView.swift`. The sign-in they use is the
Artifacts pane's, and [artifacts.md](artifacts.md) says how that works.

## One sign-in, three panes

There is one list of claude.ai accounts, `ArtifactCenter.accounts`, kept in
`artifact-accounts.json`, and one web store per account. Projects and Search
Chats sign in through it and keep nothing of their own, so an account signed in
from any of the three panes is in all three. `ProjectCenter` watches the list
and `lastSignIn`: an account that goes is dropped from every list and result at
once, and one that arrives is asked for its projects (if the Projects pane has
been shown) and searched again (if a search is on screen). What one pane learns
about a sign-in, accepted or refused, goes back through `noteSignIn`, so the
account chips in all three agree.

A list or search still running when its account is signed out writes nothing
when it comes back. It used to: an artifact load wrote its list back after
the sign-out and the next sign-out merged every list kept, and a search kept
the accounts it started with and added the gone account's hits to its
results. Every write now asks first whether the account is still listed, and
every merge reads only the listed accounts' lists.

The `X-Frame-*` headers are the artifact service's alone. `ClaudeWebSession`
adds them only to `/api/frame/` paths. The rest of claude.ai is asked as its
own pages ask, without them.

## The requests

Read off claude.ai's web client in November 2026 by watching its own Projects
page and its search box. None is documented.

- `GET /api/organizations/<org>/projects_v2?include_harmony_projects=true&limit=30&offset=N&order_by=latest_chat`
  answers `{data, pagination: {total, limit, offset, has_more}}`. The Projects
  page itself asks the older `/projects` with the same parameters but no
  offset, which answers a bare array of at most thirty; `projects_v2` answers
  the same rows and pages. An archived project carries `archived_at` and is left
  off, as the page leaves it off. Five pages at most.

  On 11 November the Windows build found `projects_v2` answering an empty
  list for an account whose chat organization held one project, which the older
  `/projects` listed. Windows now asks `/projects`, reads its bare array, and
  stops at a page that adds nothing new in case `offset` is ignored there.

  That one project had been moved into the Beta Projects, and the classic list
  keeps it archived with `moved_to: {channel_tagged_id, moved_at}`. Beta
  projects are channels of the Code service: the Projects page asks
  `GET /v1/code/channels?scope=joined&include_members=true&include_archived=true&limit=200`
  with the same `anthropic-beta`, `anthropic-version` and `x-organization-uuid`
  as the Code session list, and is answered `{data: [{id, name, topic,
  visibility, archived_at, disabled_at, last_activity_at, …}]}`. Windows lists
  both, and a channel list that will not answer leaves the classic ones shown.
  A Beta project opens at `/code/project/<id>`; at `/project/<id>` claude.ai
  says it couldn't load it.

  That page hands itself to the desktop app through `claude://`, which reaches
  the main Claude, signed in as someone else. Windows opens a Beta project in a
  window of Graft's on the account's own store instead (`ClaudePageWindow`): it
  refuses every external scheme, sends any address off claude.ai to the browser,
  and is closed before the store is removed at sign-out.
- `POST /api/organizations/<org>/conversation/search/v2` with
  `{"query", "n": 25, "target_snippet_size": 100}` answers
  `{data: [{conversation, matched_snippet: {text, matches}, title_matches,
  semantic_rank, …}], next_page_token, executed_mode}`. Match ranges are
  `{start, end}` in UTF-16 units, as the page's script counts. **Archived chats
  come back with the rest**, marked `is_archived`; the box hides them until
  "Show archived" is pressed, and pressing it sends nothing new. A deleted chat
  never comes back, and nothing on this Mac keeps one, so the search cannot
  find it.
- The box's Code tab does not search on the server. It lists every Code session
  with `GET /v1/code/sessions?limit=200[&cursor=…]` and matches titles in the
  page. Without `anthropic-beta: ccr-byoc-2025-07-29`, `anthropic-version` and
  `x-organization-uuid`, that list answers 400. One walk with no `statuses`
  returns active and archived alike. On the development account it was 519
  sessions in three pages, 485 of them archived. The page also asks
  `statuses=archived`, and every session that list held was already in the
  first. A session is listed as `cse_X` and opened at `/code/session_X`.

- Windows opens the Chats pane on each account's recent chats:
  `GET /api/organizations/<org>/chat_conversations?limit=30&order_by=updated_at`,
  asked again with `&starred=true` so a starred chat older than the latest
  thirty is still pinned. It answers a bare array of conversations (`uuid`,
  `name`, `project_uuid`, `is_starred`, `is_archived`, `updated_at`); a
  `{data}` wrapper is read as well. Seen working on a signed-in account in
  December 2026. The list is asked once when the pane first opens and on
  Refresh, never on returning to it.

A search is one `POST` per account, plus the session list, which is kept for
two minutes so a second search in a row does not walk it again. Nothing is
asked as the query is typed, only on Return or the Search button, and changing
a filter asks nothing. Return does nothing while a search runs, as the button
does nothing: a list cut short is not kept, so a held key started one walk of
it after another. A search asks for projects only from an account never asked
for them, so it can name the project a chat is in; it used to ask every
account again whenever no account had a project.

A session list that is refused or fails partway leaves the account's chats
searched and its Code sessions unknown; it does not fail the search, and it
does not sign the account out. A 403 from it is asked about at `/api/account`
first, as every 403 outside the account page is (see
[artifacts.md](artifacts.md)).

## Where a Code session ran

A Remote Control session's transcript in `~/.claude/projects` carries a
`bridge-session` line whose `bridgeSessionId` is the same `cse_…` the server
lists. That is the whole link between the two, and it is exact:

- **On this Mac:** a transcript here carries its id, and its folder's home or
  drive exists here (`Graft.sessionFolderIsHere`, the same test the sweep uses).
- **On another Mac:** the server lists it as a `bridge` session and either no
  transcript here carries its id, or the one that does names a home this Mac
  does not have, because it was carried over. A session run here whose
  transcript has since been deleted reads as another Mac's. Nothing can tell
  those apart.
- **In the cloud:** `environment_kind` is `anthropic_cloud`.
- **Gone from claude.ai:** a transcript here, owned (`ownerAccountUuid`) by a
  signed-in account, whose ids are none of the ones that account lists. This is
  only claimed when the account's whole list was read. If the walk stopped at
  its page limit or failed partway, a session past the end is unknown, not
  gone. The transcript must also be owned under the organization the list was
  read for (`ownerOrganizationUuid`), and its last line must be older than the
  start of that list's walk. Such a hit has no link and opens its transcript
  in Finder.

An account in two organizations has a session list in each, and the search
reads only one of them, so a session of the other was called gone while it was
still on claude.ai. A session begun here after the list was read is not in it
yet, so it was called gone too until the list was walked again.

The first live search, on 9 November, called two transcripts gone that were
the earlier halves of a conversation still open. Claude gives a conversation a
new command line session as it goes, and each one registered a session of its
own on claude.ai; this one had begun under another account's login, so its
first two halves were owned by the account searched, and its live half by the
other one. The record names those halves in `priorCliSessionIds`, the same list
the sweep calls `superseded`, and a transcript it names (`carriedOn`) is now
never called gone: the conversation it belongs to is not.

The transcripts are read out of the sweep's `transcript-cache.json` wherever its
entry still matches the file's date and size. A transcript the sweep has not
reached is parsed with the sweep's own `sessionFacts`, and **the cache is never
written from here**. On the development Mac, 330 transcripts with a bridge line
took 2.9 seconds cold, so the read is kept for two minutes, as the session
lists are, but it is never older than the list it is set beside
(`localReadServes`): one read before the list misses whatever began here in
between, which the list holds and would place on another Mac. The two used to
be kept two minutes each from reads of their own, which let either be the
older one. A search waits for a read already under way rather than starting a
second.

## Filters

Kind, status, where, age, account, project and starred, all behind the one
filter icon beside the Search button, filled while any narrows. Status starts at
Active, as claude.ai's box does. A place, a project or a star belongs to one
kind only, so asking for one leaves the other kind out rather than letting it
through: **No Project** means a chat outside every project, never a Code
session.

## What has been seen working

The requests above were checked read-only in a browser and the transcript
reader against local transcripts. With two free accounts in isolated storage
on Mac, Projects and Artifacts loaded both lists again after a restart.
Cancelling Sign In Again left both accounts in place. Signing out of one
left the other able to refresh. The [full case](../Tests/manual/projects-and-search.md)
also compares search results and opens a chat and a Code session; loading
the lists alone does not cover those steps.
