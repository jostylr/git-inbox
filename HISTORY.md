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

## Git Inbox 0.8 · Reconcile matching local edits

Requested 2026-12-24T13:35:37Z · Git Inbox development

Recognize when a single checkout on main already matches a full commit in an incoming branch or bundle. Show the remaining changes and offer a separate merge action. Save a recovery ref, patch and original index, then apply the remaining files and history. Reject unexpected changes and roll back if main cannot advance.

64 automated checks passed. An isolated rehearsal with the five-commit paper bundle matched 255 files, updated 14 Lean files and added history. Verified the signed 0.8 build.

This review covers the Git Inbox source only. The pending paper review can be approved independently in version 0.8.

### my-helpers/git-inbox · work/reconcile-matching-edits

- `85709ca186` Reconcile exact local snapshots during Git Inbox branch and bundle reviews
