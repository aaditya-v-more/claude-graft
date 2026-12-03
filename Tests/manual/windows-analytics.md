# Read Claude Code token usage on Windows

Platforms: Windows
Needs: a signed build and existing test transcripts, including a fork and a session with cache writes.
Setup: note the current language. Use existing history throughout.

1. Open Analytics. Compare the input, output, cache writes and reads with a known transcript. Count repeated message and request IDs once using the largest output.
2. Switch between Today, 7 Days, 30 Days and All Time. Check a transcript close to local midnight and group by account, model and day.
3. Choose By day. Check dates around midnight, the shared cost scale, the account legend and the totals read by Narrator.
4. Compare the estimate with the November 2026 price table. An unknown model contributes tokens but no price.
5. Refresh, leave and reopen the page. Expect the same totals without new answers. Repeat in Russian and use Narrator to select the period and breakdown.

Restore the original language. Leave profiles, transcripts and chats as found.
