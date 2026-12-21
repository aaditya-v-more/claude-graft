# Profile and sharing rules

[Back to CLAUDE.md](../../CLAUDE.md)

## Rules

### Opening a profile — [notes/opening-profiles.md](../../notes/opening-profiles.md)

- **Never touch an app Graft did not create.** Bundles are known by the `graft.json` they carry, never by name; `Claude` and `Claude Graft` are reserved.
- **Profile folders are validated:** one plain component, never `Claude` or a path. Only a new Mac shortcut may opt into a [verified custom base](../opening-profiles.md) instead of Application Support. Compare names ignoring case (`Graft.isNamed`); never delete a custom profile or Graft's own folder.
- **One profile folder, one shortcut.** A new shortcut is never offered a name whose folder another shortcut kept through a rename or that is still on disk (`uniqueName`), typing its name never gives it such a folder (`suggestedFolder`), and `Installer.install` refuses to put a new or moved shortcut on a folder another one uses. A shortcut's app is looked up with the whole list (`among:`) and its figures by shortcut, never by folder alone; a name another shortcut was created as is that shortcut's app, never looked up or written over for another.
- **Every route that opens a profile asks first** through `ChatConflict`; the suite fails if one of the three views stops naming it.
- **A missing shortcut is never permission to open another profile.** `ProfileOpener` reports an error instead.
- **Opening a profile that is already open shows the Claude that is there.** Nothing in `Sources/App` calls `Graft.launch` directly.
- **A shortcut behaves like the Graft that built it.** `Installer.refreshLaunchers` replaces stale launchers by version stamp, so launcher changes need a version bump.
- **The bundle's `graft.json` is what runs, not `shortcuts.json`.** `Installer.refreshConfig` repairs the bundle at every launch.
- **A shortcut's app is found by the profile it opens,** its names first: `Installer.installedBundle(for:among:)`, the one lookup Open, the repairs and Delete share.
- **`refreshConfig` repairs the source and never moves the profile.** A folder reaches the bundle only through Update; until then the window holds a created shortcut's folder edit back.
- **The pid comes from `ps`, never pgrep;** `isClaudeProcess` picks the browser process out of the helpers.
- **A bundle is not an instance:** `launch` passes `-n`, and no `--user-data-dir` for the main profile.
- **Every `pgrep` on `user-data-dir=` is anchored with `([[:space:]]|$)`.**

### Sharing chats — [notes/chat-sharing.md](../../notes/chat-sharing.md)

- **Never destroy what a profile owns.** What a link replaces goes to `.<name>.graft-own` first; a profile is never grafted from itself.
- **A stash already sitting there is not proof of a duplicate.** `stash` folds the two together.
- **An unreadable `config.json` is not an empty one.** Ask `readableConfigJSON` before writing it or deciding where chats go.
- **A mirrored folder holds both histories, and the stash says which was whose.** Seeding runs on the first pass alone, and `mirrored-chats.json` decides which pass that is.
- **Going back is a handover, not a delete.** A copy goes only when the other side holds the same bytes at that moment.
- **A folder that lost everything at once was moved, not cleared.** Forget the baseline; `forgetStalePairs` drops dead pairs.
- **The baseline says what the filesystem did, never what a pass meant to do.**
- **Two sides that both moved are merged field by field** against the fields at the baseline (`mergeRecordFields`, kept in `ClaudeGraft/mirror-fields/`), so an archive or an unarchive survives the other side merely showing the chat. A field both changed is settled as the whole record used to be, and so is a record whose `lastActivityAt` went back, except that an archive state both changed comes out unarchived; `isArchived` counts as decided where `resumedAt` moved.
- **A chat both sides carried on is split, never merged:** both `lastAssistantUuid` moved to different values and both `lastActivityAt` forward, and only with neither Claude open. The borrower's half takes a new name; both are titled with their Claude's name (`claudeName(of:)`). An archive, a rename or a look never splits a chat.
- **A readable record beats one that is not,** and a pass goes round its pairs until a round moves nothing.
- **One pass at a time, across processes:** `Graft.withStateLock` holds `ClaudeGraft/state.lock` over every read-modify-write of `mirrored-chats.json` and `session-records.json`, and is let go before `launch` takes the launch lock. On Windows a pass that cannot get it in time does not run (`StateBusyException`).
- **Nothing goes to the stash before the source has been read.**
- **A stash beside a folder blocks withdrawal as well as filing** (`mayFileRecords`, both directions).
- **Every way out drops the pairs**, and a pair is read by its borrowing half: `mirrorPairs(borrowedBy:)`.
- **A first pass that finds a stash already there is a second one;** `dropBorrowedCopies` runs only on a folder resolving inside the profile.
- **A source that moved is a re-pair, not a first pass:** `firstPass` is asked before any pair is dropped, and `repair` hands the old source its copies back first.
- **Chats an account switch left behind are copied, never moved,** and nothing moves while any Claude is up.
- **That offer is silenced at the door, never in the window.**
- **A new Claude reads its own chats;** only `ContentView.add()` says so, and on Windows `ProfileEditor.Edit` for a new draft. `Shortcut`'s default and decoding stay `.main`, so no saved Claude changes what it reads.
- **A store may spell account and organization by their first eight characters** — `counterpartDirectory`. Every walk asks `isDirectory`; `skills-plugin` is not an account.
- **An unfiled chat is unfiled only under the profile reading it.** Claude compares `originCwd` with its own `scratch-workspaces`, so a mirrored scratch record gets a local alias on each side and its `originCwd` stays out of the digest. Only a record holding both `"originCwd"` and `scratch-workspaces` as bytes is parsed to ask (on Windows, the folder in any case).
- **A walk that reads records whole lets each go before the next:** an `autoreleasepool` per record in the mirror, the sweep, the menu bar's look and sidebar sync. Nothing else drains on their queues, and 2.2.0 grew past 40 GB on a 66,000-record history.
- **A pass that moves nothing writes nothing:** `mirrored-chats.json` holds every pair and is saved only when a pass changed its own. The suite measures the walks' heap, writes and CPU against a large history.

### Session records — [notes/session-records.md](../../notes/session-records.md)

- **A profile writes no record into a folder that resolves outside itself.** That, not the account, is why grafted profiles lose sessions and archives.
- **Ownership is `ownerAccountUuid` on the `bridge-session` line,** set by the machine's command line login and never read back.
- **The sweep writes the record** and keeps it current until Claude rewrites it in its own shape.
- **A filed record never grants more than its transcript says:** no `chromePermissionMode`, `permissionMode` falls back to `default`, and a record in the older shape is rewritten (`olderSessionRecordData`).
- **A record you cannot see is neither deleted nor unfiled.** A store must have been read (`StoreContents.stores`) and missing twice (`vanished`) before a withdrawal; `isStashedAway` checks every folder up to the store, and a record the walk found is in sight whatever stash sits beside it.
- **A record remembered where nothing exists any more is a pair to drop.**
- **A conversation carried on or asked again is not a second one** — `superseded`, `resumedCopies`. **A fork is**, and only its record says so: keep `forks` in `session-records.json`.
- **A Claude this app did not make is read, never written to** — `recordFilingProfiles`.
- **A session from another Mac is not a missing one:** `sessionFolderIsHere` asks whether its home folder or drive exists here, never the folder itself.
- **The sweep runs on no timer:** at a launcher's open, at Graft's start, when the dropdown opens and a few seconds after any Claude quits. A cold pass must stay cheap enough to stand in front of a window opening.

### Usage and credentials — [notes/usage-and-credentials.md](../../notes/usage-and-credentials.md)

- **Credentials are borrowed, never taken,** unless a feature absolutely requires taking them, and none does yet. Only the access token is decrypted; nothing is written back; a token goes to `api.anthropic.com` alone, `platform.claude.com` sees only a pane sign-in's one-time code, and claude.ai sees only an artifact sign-in made in Graft's own window, which Graft never reads.
- **A borrowed token touches no cache:** it goes out through `UsageAPI.session`, ephemeral with no `URLCache`; nothing names `URLSession.shared`, and a launch empties its cache.
- **The keychain is asked once, and only when asking is the way through** — `ClaudeCredentials.mayRaiseDialog`, made silent by `SecKeychainSetUserInteractionAllowed`. A pass told no asks no other profile (`UsageMonitor.prompting`), and Start Session's follow-up refresh asks nobody.
- **A session starts on a press, or for an account with Auto-start on.** The suite fails on a caller beyond the three buttons and the pool's `startSession(account:)`, or one wired to `onAppear`, `onReceive` or a timer. `SessionStarter.startUnasked` has one caller, `AutoSessions.consider`, reached only by its own minute timer and a switch being turned on; it raises no dialog, and `due` and `next` say when.
- **A signed-in account's figure is the newest of three:** the usage endpoint where its login carries `user:profile`, a Claude on the same account, and its own answers' headers (`entry(forAccount:)`).
- **One account, one figure:** both detail views read `UsageMonitor.entry(for:)`.
- **No five-hour limit is not 0%:** `fiveHour` is nil for such an account, never zero; the menu bar shows its week as `W`, and Start Session is hidden.
- **Polling:** `mayUseCache` gives five minutes to a tick, two for an open profile, a minute for the dropdown, two seconds for a press; `arrival` queues rather than drops; only the service's failures back off (`cameFromService`), a local one is retried next pass under its own name, and `Retry-After` wins until a failure arrives without one.

### Dictation — [notes/dictation.md](../../notes/dictation.md)

- **Off until switched on.** The switch asks for Accessibility and microphone access on Mac and checks microphone access on Windows.
- **What is said goes to `api.anthropic.com` alone,** with a borrowed `user:inference` login through `UsageAPI.session`; the login rides in a header, never the address. Nothing said is written to disk but by History, nor ever to the diagnostics log.
- **Only keys that type nothing are offered.** An unknown stored key reads as Right Command on Mac and Right Ctrl on Windows.
- **The microphone opens with the press; nothing is sent or shown until it outlasts a tap or is doubled** (`DictationGesture`). Another key under the held one is a shortcut and discards the recording, and so does a click before the press outlasts a tap; after that the pointer ends nothing, and scrolls are not watched.
- **A recording ends by itself** at ten minutes, after forty-five quiet seconds hands-free, and when the microphone goes (`DictationLimits`), typing what was heard; sleep, a locked screen and the switch going off discard it.
- **With History on, what a recording heard is kept however it ended,** typed or not, except after Escape and when a password field had the keyboard while it ran (`metPassword`). One cut short is kept at once and still written down to its end (`putAway`), the corrected text replacing its entry in place; with History off it is dropped at once, and no sound leaves after the pill has gone. One under way is written to its own file every two seconds, which the next launch folds in (`DictationHistory`).
- **A release may go unseen,** so the clock asks the keyboard itself whether the key is still down.
- **Words are typed, never pasted,** on one line with modifier flags cleared; a password field is never typed into, and what cannot be typed, or was written down after the person moved to another app, goes to the clipboard and says so.

### Shared usage

[Shared usage rules](shared-usage-rules.md)
