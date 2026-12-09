# Choose the organization shown across accounts

Platforms: Windows
Needs: a signed Graft build and a test login in two organizations with different existing projects and artifacts.
Setup: note the organization shown and a read-only search that gives different results in the two organizations.

1. Open Artifacts and choose the second organization from the account chip. Expect the previous list to clear while the new one loads.
2. Open Projects and Search Chats. Run the same search in both organizations, changing the choice while the first request is still loading. Expect only results for the final choice, including after both requests finish.
3. Sign in again with the same test account. Expect the selected organization to stay selected.
4. Repeat with Russian selected. Inspect the checked menu item and its accessible name with Narrator.

Restore the original organization and language. Leave chats, artifacts, memberships and projects as found.
