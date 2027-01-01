# Order accounts and schedule session starts

Platforms: Windows
Needs: a signed build, two disposable signed-in profiles and a disposable account signed in from Accounts. Claude Code must be installed for the standalone account. Use only accounts approved for a short session-start request.
Setup: record the accounts' use order, schedules, auto-start settings and five-hour resets.

1. Open Accounts. Compare the figures and resets with the same profiles in the tray. Choose My order, then drag the second card above the first. Navigate away and back. Expect the order to persist.
2. Drag a card down as well as up and check that the numbers follow the new order.
   Watch the other cards while you drag, when you drop, and when you use Move Up: each should glide to its place, and none should move when you open the page.
   Turn off Animation effects in Windows, reopen Graft and check that the cards change places at once.
   Start from By weekly reset and check that a drop in a different place selects My order.
   At minimum window height, use enough disposable accounts for the list to extend past the viewport.
   Drag a card to the visible edge and hold it still. Check that the page keeps scrolling so you can drop it on a card that was out of view. Move sideways off the page and check that it stops.
   Roll the mouse wheel over a card and check that the page scrolls.
   Start a drag and press Esc after moving the pointer to a different place. Check that the saved order stays the same.
   Let shared usage refresh during a drag and again while a card's context menu is open.
   Check that the drag and menu stay available and the figures update once each interaction ends.
   Tab and Shift+Tab through the cards and their Auto-start switches, clock buttons and weekly usage buttons.
   Use the controls with the pointer and try to start a drag on each one.
   Check that each control keeps its usual behavior and only the card surface starts a reorder.
   Open a card's menu by right-clicking and by focusing the card and pressing Shift+F10.
   Repeat with Narrator, checking that it identifies the account and that Use First, Move Up and Move Down work where applicable.
3. Enable Auto-start on a test profile and add a time a few minutes ahead. An open window must stay open. With a closed window and a live reading, the account should receive one start at the appointed time.
4. Reopen Graft after that attempt. Expect the same schedule and no second start. Remove the time and switch Auto-start off.
5. Choose a standalone account with a closed window. Add a time a few minutes ahead and check that its Auto-start switch turns on. At that time expect one short start on that account, within two more minutes if no figures have arrived. The current CLI login and saved conversations should stay as you found them.
6. Reopen Accounts and check that the time survived. Disable Auto-start and confirm the time stays in the clock menu. A second enabled name for the same account and organization must respect the first start's cooldown.
7. Switch to Russian and repeat the navigation and order changes with Narrator. Check long names, the minimum window width and the sidebar scrolling above its pinned Claude Graft section.
8. Leave Accounts, a Claude's page with a shared account and the Command line page each open for over a minute. Check that the bars stay still, ages and countdowns still move, and a new figure moves the bar from where it was. Repeat after switching the theme. Then close and reopen the tray flyout grouped by account several times: the relay accounts' bars must open where they stand. Quit and start Graft, and open the flyout at once: each relay account that has reported usage shows its last figures and how old they are. Press Refresh Usage with the flyout open and expect any change of height to glide.

Restore the original order, times, toggles and language. Leave existing conversations as found.
