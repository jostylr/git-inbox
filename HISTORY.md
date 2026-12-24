# History

## Bring Git Inbox 0.7 and the personal Codex workflow under version control

Requested 2026-12-24T13:23:51Z · Git Inbox setup

This is the first source review for Git Inbox. The new local main contains only ignore rules.

The first commit adds the menu-bar app, branch and bundle reviews, grouped Git operations, thread notices, command-line helpers and tests. The second adds the personal Codex workflow, its installer and the user guides.

All 57 automated checks passed. The installed instructions match, both live queues responded, and an isolated copy merged these exact commits with the expected history and branch cleanup.

Approval switches this checkout to main and adds HISTORY.md. Build products, queues and editor files stay outside Git. No remote is configured and nothing will be published.

### my-helpers/git-inbox · work/git-inbox-0.7

- `74e3ddd8b1` Add Git Inbox 0.7 menu app, Git helpers and integration tests
- `eecd2ad09f` Add personal Codex workflow, installer and Git Inbox guides
