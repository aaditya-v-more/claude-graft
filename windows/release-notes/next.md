The next release brings account ordering, scheduled starts, dictation and
analytics to Windows, and makes changing a shortcut or its shared chats safer.

## Accounts and conversations

Choose which accounts a Claude can use, put them in your preferred order and
pick one for the next conversation. The taskbar can show usage for the account
answering you. The flyout lists recent conversations and lets you change the
account for one of them without changing the order for the rest.

Auto-start can start a session at times you choose. Signing in again checks
the account, organization and permissions before replacing an existing login.
Refresh Usage respects the wait the service asks for.

## Finding things

Chats opens on recent conversations, including older chats you starred.
Analytics shows daily token use by account and what it would have cost at
API prices. Settings has a page for each category. You can dictate into the
app in front, and a late correction cannot restore a recording you deleted.

## Profiles and files

An old shortcut checks where its profile moved before opening it. Two names
that differ only in case do not give Graft permission to delete a shared
folder. If Graft cannot safely remove a profile, it keeps the shortcut and
its links.

Changing chat sources returns edits to the previous source first. An unreadable
history or a failed save postpones the switch. Stopping sharing preserves the
source's history. A failed sidebar sync rolls back earlier writes, and a failed
artifact export leaves an existing destination intact.

## Upgrading

An installed copy checks for updates automatically. For a fresh installation,
run `ClaudeGraftApp-win-Setup.exe`. There is no need to delete your old
profiles or recreate your shortcuts.
