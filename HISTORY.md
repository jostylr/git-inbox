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

## Git Inbox 0.10 · Multiple folders, one-click sync and visible results

Requested 2026-12-24T18:54:12Z · Git Inbox development

Sync recent merges with one click. Fast-forward clean incoming changes or dry-run, publish and verify clean outgoing commits. Open the next preview automatically for guided steps. Pause for divergence, local edits and outgoing submodule changes. Allow fetch and pull-only requests.

Watch multiple parent folders and individual checkouts in one menu. Keep separate queues, label same-name repositories and support grouped reviews across folders. Show Synced with the repository and branch after success, or No remote configured when origin is absent and there are no remotes.

Include optional Codex onboarding, allowed GitHub owners, portable helpers, source export and distribution instructions. Existing 0.9 settings carry over. All 84 automated checks passed, including disposable remotes, same-name repositories and removal and restoration of a folder. Verified a universal local build and source ZIP.

Missing remote warnings now appear in red. Synced stays green and Sync paused stays orange. All 23 tray checks passed after the color change.

Approval merges all three commits locally. No GitHub publication or Apple notarization. Quit and reopen Git Inbox for 0.10 if still running an earlier version.

### my-helpers/git-inbox · work/one-click-sync

- `aed3f80f0e` Add one-click sync, workspace setup and portable Git Inbox distribution
- `0deee44c9f` Watch multiple repository folders and show explicit per-repository sync results
- `0f711918eb` Show missing Git remotes in red in the sync menu

## Git Inbox 0.11 · Show live Git output, elapsed time and test progress

Requested 2026-12-25T02:17:23Z · Git Inbox progress

Show a live panel for Git operations, including pre-push tests and grouped pushes. Pause the display to read output or open the last 120 lines after completion. Playwright, TAP and Node test counts depend on runner output. All three test suites passed, including a local push that waited for the first test result to be observed. Verified the signed local app build. No changes to approvals or receipts.

### my-helpers/git-inbox · work/live-git-progress (bundle)

- `35a6b5f9c9` Show live Git and hook output, elapsed time and test progress in Git Inbox

## Git Inbox 0.11.1 · Recognize unchanged submodules in matching edits

Requested 2026-12-25T02:28:49Z · Calculator conflict

Allow matching local edits with clean, unchanged submodule checkouts. Verify the pin and checkout before and after reconciliation. Dirty, staged, missing, symlinked and changed checkouts still block the operation. All three suites passed. A read-only preview of the original calculator request matched 90 files and vendor/analytic. A disposable copy merged with only HISTORY.md added relative to the submitted tip. The real calculator review remains separate.

### my-helpers/git-inbox · work/reconcile-unchanged-gitlinks (bundle)

- `ae4abd314b` Reconcile exact local edits with unchanged, clean submodule checkouts

## Git Inbox 0.12 · Replace pending reviews and expand the window

Requested 2026-12-25T16:12:16Z · Git Inbox reviews

Add retract and supersede for pending reviews, protect active approvals and keep receipts linked. Update thread instructions and support upgrades from 0.11.1. The resizable window shares the current selection and live output. This revision keeps the window size when visiting Settings. Core, review and UI tests cover failed and grouped replacements, active decisions, diff resizing and the Settings round trip. App built and signature verified. Completed reviews stay closed.

### my-helpers/git-inbox · work/retract-supersede (bundle)

- `5c49095b35` Support retracting and superseding pending Git Inbox reviews
- `69d8d8cce5` Open the current review in a resizable Git Inbox window
- `1512f2e228` Keep the expanded window size when opening settings
