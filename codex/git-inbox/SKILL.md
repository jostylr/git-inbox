---
name: git-inbox
description: Use Git Inbox on this Mac for local coding work inside the configured repository folder involving authorized commits, read-only Git metadata, branch or bundle reviews, retracting or superseding pending reviews, grouped submodule merges, sync or push requests. Also use for Git Inbox status and for thread blockers needing the user's input or access. Skip routine read-only Git inspection.
---

# Git Inbox

Follow the user's scope and exclusions. Preserve unrelated files and existing work. Treat a request, acknowledgment or receipt as information only. Leave approval of merges, cleanup and publishing to the user in Git Inbox.

## Connect

Use the Mac helpers at `D=$(cat "$HOME/.agents/skills/git-inbox/helpers-path")`. Read `$D/THREADS.md` for review and notification examples. Consult the relevant section of `$D/README.md` for sync, individual commit or publishing tickets. Do not run Git Inbox commands unless this session can access those helpers on the same Mac.

Check availability with `python3 -B "$D/inbox.py" ping`. If access fails, try `ping --shared` and use `--shared` on compatible submissions if it works. A timeout may mean the app is busy or closed. If a request was written, keep its ID and verify its status before retrying. Distinguish queued, seen, merged and published. If no queue is accessible, tell the user here.

## Prepare authorized commits

1. Inspect each target's root, branch, HEAD, staged and unstaged diffs, untracked files and any ongoing Git operations. Identify what belongs to this task before editing. Leave unrelated repositories and submodules alone. Never discard, stash or reset existing work to make a review pass.
2. Use a dedicated local branch from the intended base. Prefer a separate worktree for concurrent work. If Git metadata is read-only, reuse an appropriate writable clone or clone the original local main into a new private directory as described in THREADS.md. A clone omits uncommitted edits. Transfer only the intended changes, including new files and deletions, without disturbing the original.
3. Test the changes. Stage explicit paths or selected hunks, inspect the staged diff, and commit coherent units when authorized. Check the final status of both the original and working copy. Verify the intended work is actually committed and report anything remaining. Keep the clone until the user verifies the result.

## Submit one review

Use `python3 -B "$D/inbox.py" review TARGET --thread LABEL --title TITLE -m DESCRIPTION` with the original target checkout inside the configured repository folder. Include what changed, why, checks and outstanding risks. Inspect the full commit range against the target's local main and verify scope before submitting.

- Use `--branch NAME` for a local feature branch. For a separate working copy use `--from-clone COPY`, or `--bundle FILE` for an existing single-ref bundle. A single bundle offers **Save as local branch** when the target checkout has edits. An import does not merge the work.
- Group related repositories with the primary as TARGET. Add components via `--include REPO BRANCH`, `--include-clone TARGET COPY` or `--include-bundle TARGET FILE`. Use `--branch main` only for a primary receiving history and pointers alone. Git Inbox merges the primary last and writes HISTORY.md there. Check the resulting pointers and each repository after approval. If interrupted, identify completed steps before requeuing.
- Record the returned UUID. Check `python3 -B "$D/inbox.py" status UUID`. Verify actual branches, commits and remaining edits before reporting completion. Keep publishing separate.

## Update a pending review

Before sending revised work, check the prior UUID with `python3 -B "$D/inbox.py" status UUID`. Manage only this thread's own requests or an exact review the user has asked you to manage. Match the thread, repository and UUID. Never infer ownership from the label alone.

- For a pending revision use `python3 -B "$D/inbox.py" supersede OLD_UUID TARGET --thread LABEL --title TITLE -m DESCRIPTION` with the complete updated review options. Keep the original thread label and primary repository. Include every component still needed. This also works as `review TARGET --supersede OLD_UUID`. Use this instead of queuing duplicate reviews or asking the user to decline the old one.
- If the review is obsolete without a new submission, use `python3 -B "$D/inbox.py" retract UUID --thread LABEL --reason "REASON"`. When the replacement is already pending, verify it first and name its UUID in the reason.
- Verify the old status and any new UUID. Report both. If busy or interrupted, check status before retrying. If already merged or saved, inspect the actual refs and submit only outstanding changes based on current main. Respect declines. Neither command undoes completed work or applies to notices, commit tickets, sync or pushes.

## Sync or publish

For a requested status check use `python3 -B "$D/request.py" fetch TARGET`. For incoming changes only use `python3 -B "$D/request.py" pull TARGET`. This can fast-forward a clean checkout and cannot publish. Read the receipt and check the actual branch before continuing. Use `request.py sync TARGET` only when the user asks for two-way sync. The user's Sync click can publish all outgoing commits after a dry run. For publishing, queue a dry run first with `python3 -B "$D/request.py" push TARGET --dry-run`. Check the adjacent .json.result and verify the reviewed tip and destination before requesting a separate live approval. For dry-run-only work stop after the simulation.

For authorized grouped publication from an umbrella, run `python3 -B "$D/request-batch.py" COMPONENT1 COMPONENT2` with the selected relative submodule paths. This requires the workspace queue and waits for receipts, then queues live approvals. Keep the helper running. Publish the umbrella last after component verification. Never approve a ticket yourself.

## Ask for attention

For a genuine blocker requiring the user, send one concise notice with `python3 -B "$D/inbox.py" notify --thread LABEL --kind input "QUESTION"` or use `--kind access`. Name the decision or action and where to respond. Avoid secrets. Mention the blocker in the thread as well. An acknowledgment only clears the notice. Use `python3 -B "$D/inbox.py" resolve UUID` for your own notice when resolved. Continue independent work while waiting.
