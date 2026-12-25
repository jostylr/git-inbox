# Using Git Inbox from a thread

Use this workflow when the user asks for Git Inbox. The app and thread must see the same Mac filesystem. Follow the user's instructions about which work to commit. A request or an acknowledgment never grants permission.

Set `D` to the folder containing the Git Inbox helpers. After installing the optional instructions, use `D=$(cat "$HOME/.agents/skills/git-inbox/helpers-path")`. Otherwise use the helper directory provided by the user. The allowed folders are stored as `root` and optional `additionalRoots` in `~/.config/git-inbox/settings.json`.

The helpers choose the queue from the target checkout. For grouped reviews, members can come from different allowed folders. The primary checkout determines the queue. For a connection check or notice, run from the desired folder. Outside all folders the first available folder is used. The status command searches every configured queue.

## Retract or supersede a review

Use Git Inbox 0.12 or newer. Keep the UUID returned by each submission. Check status before revising. Act only on your own submission or the exact request the user identified.

```sh
python3 -B "$D/inbox.py" status "$old"
```

For a pending branch or bundle review with new work, replace it in one command. Supply the full review, including every component still required. Reuse the thread label and primary repository. The helper uses the original queue. The alternative syntax is `review TARGET --supersede UUID`.

```sh
python3 -B "$D/inbox.py" supersede "$old" . --branch work/calendar-keys \
  --thread "Calendar navigation" --title "Support month and year shortcuts" \
  -m "Adds year shortcuts to the earlier changes. Keyboard tests pass."
```

When the request should simply close, retract it. If another request is already pending, check that it covers the intended work first.

```sh
python3 -B "$D/inbox.py" retract "$old" --thread "Calendar navigation" \
  --reason "The feature is no longer needed."
```

Verify the old status and the new UUID if any. A superseded review points to its replacement. Report the IDs to the user. If the review is busy, check again after the operation finishes. A completed decision stays closed. If it merged, compare the actual branches with the proposed work and prepare only the missing changes on current main. Do not reopen a declined review without user direction. Notices use `resolve`. Commit, fetch, sync and push tickets have separate controls.

## Request incoming updates

Run from the intended checkout. Choose only the command that matches the user's request.

```sh
python3 -B "$D/request.py" fetch .
python3 -B "$D/request.py" pull .
python3 -B "$D/request.py" sync .
```

Fetch checks the remote and updates only the tracking branch. Pull also fast-forwards a clean checkout when only the remote is ahead. Neither publishes. Only request sync for two-way updates. The user's Sync button can authorize a dry run and live push together. For a standalone publication, request a dry run and a separate live approval. Check the adjacent `.json.result` file and the actual checkout before continuing. Never approve your own request.

## Prepare a branch

1. Inspect the checkout, branches and staged, unstaged and untracked changes. Preserve other people's work. If commits are authorized, work on a dedicated local branch based on the intended local `main`. Check the base with the user if it is unclear. Avoid switching a checkout that another thread is using.
2. For concurrent work, use a separate Git worktree if permitted. One example from a clean repository is `git worktree add -b work/calendar-keys ../calendar-keys-work main`. Keep worktrees inside an allowed repository folder. When submitting a review, pass the path to the checkout on `main` and specify the other branch by name. Git Inbox retains branches in active worktrees. It never removes a worktree. For a single checkout Git Inbox can switch from the proposed branch to `main` during approval.
3. Commit only the intended work. Run relevant tests and inspect the exact commits in `main..HEAD`. If the sandbox blocks branch creation or committing, use the separate-clone workflow below when permitted. If that also fails, send an access notice. Do not silently fall back to committing on main. Leave the history entry to Git Inbox.

## Request a local merge

Run the helper from the primary checkout. Use a short recognizable thread name and a description covering the change, reasoning, tests and remaining risks. Replace the example names and paths.

```sh
inbox="$D/inbox.py"
python3 "$inbox" review . --branch work/calendar-keys \
  --thread "Calendar navigation" --title "Navigate months with arrow keys" \
  -m "Keep the selected day visible when crossing months. Keyboard tests pass."
```

For several repositories submit one request. The positional path is the primary repository. Each `--include` gives a component checkout path and branch. Use `--branch main` only when the primary needs just the history entry and any direct submodule updates. Use its real feature branch when it has changes of its own.

```sh
python3 "$inbox" review . --branch main \
  --include ./core work/keyboard --include ./calendar work/months \
  --thread "Calendar navigation" --title "Connect arrow keys to month navigation" \
  --description-file /path/to/review.md
```

Git Inbox captures current local commit IDs. The app checks the group, merges components in order and records their results in the primary last. Only direct submodules of the primary receive automatic pointer updates. Submit independent repositories by their actual paths. Leave unrelated repositories out. If a branch advances, review the new range before submitting a replacement. Avoid duplicate requests.

## When the original repository is read-only

Use a separate local clone if authorized to make commits and the sandbox blocks branch creation in the original repository. If there is already a working clone, use it. Otherwise clone the original local main into a fresh writable directory with `git clone --no-local --single-branch --branch main "$target" "$copy"`. Set the two paths explicitly. Never overwrite an existing folder. A clone excludes uncommitted changes. Check for work in the original and transfer only changes in scope. Do not include unrelated files or secrets.

Select the original checkout on local main as the target. The app requires compatible history and a conflict-free committed merge preview for both approval choices, including **Save as local branch**. If the original is on a different branch or in use, preserve it and locate its main checkout. Resolve committed conflicts in the clone. For a single review, Git Inbox can recognize when the original files already match one submitted commit. Ask the user to check the displayed revision and **Remaining changes** before choosing **Merge and reconcile matching local edits**. This approval saves a recovery copy, applies the remaining delta and adds the history entry. If there is no exact match, preserve the edits and prefer saving as a branch. Do not clear the checkout to force a match.

Commit the intended changes in the clone. The clone’s own main or a detached HEAD also works. Keep any existing committed work on its current ref. Inspect the diff and tests before submitting. Run **one** of the following from the original repository root, replacing the example paths. The first command creates the bundle for you. The second accepts a bundle already made by the thread. Use the queue that answered the connection check below. Append `--shared` if only the shared queue answered.

```sh
inbox="$D/inbox.py"
python3 "$inbox" review . --from-clone /path/to/working-clone \
  --thread "Document review" --title "Revise the draft" \
  -m "Describe the changes, checks and outstanding questions."
```

```sh
python3 "$inbox" review . --bundle /path/to/review.bundle \
  --thread "Document review" --title "Revise the draft" \
  --description-file /path/to/description.md
```

If the working directory is the clone, replace the positional dot with the **original repository path**. The helper uses the current clone branch or detached HEAD. Use `--branch NAME` to select another branch in the clone. For an existing bundle, include just one local branch or HEAD. One way to make it from the clone is `git bundle create /path/to/review.bundle HEAD ^origin/main` if origin/main is the original base. The target needs the prerequisite commits. For grouped requests, add `--include-clone TARGET CLONE` or `--include-bundle TARGET FILE` per component. The primary is still last.

The app can save a single bundle as a local branch without changing the checkout. The status command returns the new name. To request a later merge, review the saved branch like any local branch. Leave the clone intact until the user has verified the result. Do not assume an approved import is approval to merge, delete or push.

## Check the connection

```sh
python3 -B "$D/inbox.py" ping
python3 -B "$D/inbox.py" ping --shared
```

A response gives the running version and watched folder. The check uses a temporary file without adding a Git request. If a session can only write to the shared queue, use the second command. A timeout means that the app could be closed, busy, outdated or on another filesystem.

## Ask for attention

Use one concise notice per blocker. State the specific decision or access needed and where to give it. Never include credentials. Keep the UUID from the first output line. Use `--shared` with `notify` or `review` to go directly to the Mac's private temporary inbox if the workspace queue is unavailable.

```sh
inbox="$D/inbox.py"
python3 "$inbox" notify --thread "Calendar navigation" --kind input \
  "Should the first day of the week follow the system setting?"
python3 "$inbox" notify --thread "Photo export" --kind access --shared \
  "Please allow Photos access in the simulator so I can test export."
python3 "$inbox" status REQUEST_UUID
python3 "$inbox" resolve NOTICE_UUID
```

Report the request ID and any outstanding blocker in the conversation. The user answers or grants access in the original thread or app. Acknowledge means the notice was seen. Resolve your own notice when the blocker is gone. Only notices support resolve. Status works for both notices and reviews. Receipts record outcomes and cannot authorize other operations. Leave merging, branch deletion and publishing to the user through Git Inbox.
