<div align="center">

<img src="docs/assets/icon.png" width="104" alt="Claude Graft">

<h1>Claude Graft</h1>

<p>
  <b>1× is less but 5× is too much.</b> <i>(Or 20× is less, lol.)</i><br>
  Run multiple Claude accounts side by side, on Mac and Windows.
</p>

<p>
  <a href="https://github.com/aaditya-v-more/claude-graft/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/aaditya-v-more/claude-graft?style=for-the-badge&logo=github&logoColor=white&labelColor=1C1A17&color=C2410C"></a>
  <a href="https://github.com/aaditya-v-more/claude-graft/releases"><img alt="Total downloads" src="https://img.shields.io/github/downloads/aaditya-v-more/claude-graft/total?style=for-the-badge&logo=github&logoColor=white&label=Downloads&labelColor=1C1A17&color=C2410C"></a>
  <a href="https://github.com/aaditya-v-more/claude-graft/stargazers"><img alt="Stars" src="https://img.shields.io/github/stars/aaditya-v-more/claude-graft?style=for-the-badge&logo=github&logoColor=white&labelColor=1C1A17&color=C2410C"></a>
  <a href="LICENSE"><img alt="MIT licence" src="https://img.shields.io/github/license/aaditya-v-more/claude-graft?style=for-the-badge&labelColor=1C1A17&color=C2410C"></a>
</p>

<p>
  <a href="https://graft.aadityamore.com/"><b>Website</b></a>
  &nbsp;·&nbsp;
  <a href="#install"><b>Install</b></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/aaditya-v-more/claude-graft/releases"><b>Releases</b></a>
</p>

<br>

<img src="docs/images/00-shared-usage.png" width="820" alt="Claude Graft's window as it opens, with its pages in the sidebar, Claude Code CLI and Pi among them, and a Claude drawing Claude Code usage from Claude 2 and another account">

</div>

<br>

Every Claude account gets its own Claude Desktop, all open at once and each
signed in for good. When one hits its five-hour or weekly limit, Claude Code
carries on with another's. Free and open source.

## Install

Install Claude Desktop first.

**Mac**, macOS 13 or later:

```sh
brew install --cask aaditya-v-more/claude-graft/claude-graft
```

Or take the `.dmg` from [Releases](https://github.com/aaditya-v-more/claude-graft/releases).
It is ad-hoc signed, not notarised, so the first open goes through **System
Settings › Privacy & Security**; the cask does that for you.

**Windows**, x64: run
[ClaudeGraftApp-win-Setup.exe](https://github.com/aaditya-v-more/claude-graft/releases/download/v2.2.0/ClaudeGraftApp-win-Setup.exe)
and open Claude Graft from Start. More in the [Windows guide](windows/README.md).

## Highlights

**A Claude for every account.** New Shortcut opens your Claude Desktop on a
profile of its own. Sign in once and it stays signed in. On Mac the default
is still `~/Library/Application Support`. For a new shortcut you can choose
**Base folder… (Beta) — use at your own risk**. Pick a private local folder
and keep its drive connected. Graft won’t move existing profiles or erase
a custom profile when you delete its shortcut.

**Shared usage.** As an account nears its limit, Claude Code carries on with the
next one in your order, in the same conversation. Only the answers move; your
chats and files stay where they are.

In Accounts, set a weekly target from 50% to 99% for each account. At 90%,
for example, Graft tries the others first so there’s room left for scheduled
work or chats outside Graft. It can still use the remaining allowance if no
other account has room. The default is 99%. Shared usage shows each lender’s
five-hour and weekly figures and when it last answered through Graft.

To keep an account's own allowance out of Claude Code, turn off **Use own
account** under Shared usage in its Claude. Only the accounts you added answer
there, and Claude Code waits for a reset once they are all full. Chats,
artifacts and connectors stay with the account signed in, and a request tied to
a file or tool kept there still uses it.

By default, the account that answered keeps the conversation, even after
another account resets. This preserves the prompt cache and earlier reasoning.
To switch back on the next turn, turn on **Return to the preferred account**
under **Accounts → My order**. Choosing an account for one conversation
overrides the order until you choose **Automatic**. Usage limits still apply.

When a conversation does move, because its account ran out or because you moved
it, it moves whole. To have a long one compacted first, so the next account has
less to read, set **Accounts → Compact before changing accounts** to Haiku or
Sonnet. That model writes the summary. The latest messages are kept word for
word, but some detail of the earlier ones is lost. Pi's conversations always
move whole.

**Claude Code CLI too.** Claude Code run from a terminal, an editor or an app
like T3 Code can draw on the same accounts. A second menu bar item lists recent
conversations, from Claude and from the command line, with the account each is
using, and moves one to another of its own accounts from its next message.

**Pi too.** The Pi coding agent can draw on the same accounts once it has
[@gotgenes/pi-anthropic-auth](https://www.npmjs.com/package/@gotgenes/pi-anthropic-auth).
Its page appears when Pi is on the Mac, and nothing of Pi's is touched until
you give it an account to draw on. Its conversations are listed under Pi in the
second menu bar item, named as Pi's own list names them, and move like any other.

**Usage at a glance.** Every account's five-hour and weekly usage in the menu
bar or taskbar, and which one is answering the chat in front of you.

**Analytics.** The input, output and cache tokens Claude Code has used on your
Mac, by account, model or day, and what they would cost at Anthropic's API
prices. Worked out from Claude Code's own transcripts, without sending anything.

**Auto-start.** An account's next five-hour window opens as soon as the last one
closes, or at times of day you choose.

**Claude's own dictation, outside Claude.** The high-quality dictation built
into Claude Desktop, in any app on your Mac: hold the right Command key, speak,
and the words are typed wherever your cursor is.

**Artifacts, projects and chats** from every account, in one place.

<p align="center">
  <img src="docs/images/03-dropdown.png" width="236" alt="The menu bar dropdown listed by Claude, with each account's five-hour, weekly and Fable usage">
  &nbsp;&nbsp;
  <img src="docs/images/04-accounts.png" width="520" alt="The Accounts page, with the order accounts are used in, Auto-start beside each, and an account used by two Claudes, Claude Code CLI and Pi">
</p>

<p align="center">
  <img src="docs/images/14-conversations.png" width="334" alt="The conversations menu in the menu bar, listing the last day's conversations in Claude, Claude Code CLI and Pi with the account answering each">
  &nbsp;&nbsp;
  <img src="docs/images/15-command-line.png" width="421" alt="The Claude Code CLI page, with the accounts Claude Code draws on outside Claude and the order they are used in">
</p>

<p align="center"><sub>Shared usage needs macOS 15 on the Mac. Auto-start, dictation, Claude Code CLI, Pi and Analytics are on the Mac for now.</sub></p>

## Privacy

Graft borrows each Claude's login rather than copying it, and its tokens go to
Anthropic alone. While Claude Code CLI draws on other accounts, Graft adds two
lines to Claude Code's settings, takes them out when it quits, and reads the
command line's login only to recognise its requests. While Pi draws on other
accounts, Graft puts one file in Pi's extensions folder that sends Pi's
requests to Graft's relay, reads Pi's login only to recognise its requests
and to ask Anthropic whose it is, and reads Pi's conversation files only for the
names of the conversations it lists. Analytics reads Claude Code's transcripts
on your Mac and sends nothing. Graft's cache keeps each answer's token counts,
model and time, the transcript, conversation and program it came from and
which account answered it, but never what was said. Dictation listens only
while you hold or have double-tapped its key; what it hears goes to Anthropic
to be written down, with the login of a Claude you are signed in to. Graft
never keeps the sound, and keeps the words only if you turn on its history,
which stays on your Mac and is deleted when you turn it off.

<br>

<p align="center">
  Made by <a href="https://aadityamore.com/">Aaditya More</a>, with thanks to
  <a href="https://github.com/snowtyler">Tyler (snowtyler)</a> and
  <a href="https://github.com/jamesql">James (jamesql)</a> for their help bringing Graft to Windows.
</p>

<p align="center"><sub>
  <a href="https://github.com/aaditya-v-more/claude-graft/issues/new">Report a problem</a>
  &nbsp;·&nbsp;
  <a href="https://ko-fi.com/aadityavmore">Tip jar</a>
  &nbsp;·&nbsp;
  <a href="LICENSE">MIT licence</a>
</sub></p>
