# Git Inbox

Git Inbox 0.8 is a Mac menu bar app for reviewing commits, fetching, merging and publishing. It watches `~/ai-repos/tmp/git-inbox/` and `/tmp/git-inbox-<username>/` every three seconds for JSON requests. The red count on the left shows threads needing attention. The yellow count on the right shows Git requests, including one per branch review group. Zero counts are gray and both disappear when idle. The app accepts no shell commands and only reads incoming requests while idle. Choosing a repository checks its local branch. Review single operations or approve one group of component dry runs or pushes at a time.

## Open the app

Open `build/GitInbox.app` in Finder or run the following from this folder.

```sh
open build/GitInbox.app
```

It runs only while open. It installs no login item, Git hooks, background service or global Git settings. The local build is ad hoc signed for this Mac. You can copy the app to your Applications folder. Keep the request script in this project.

## Personal Codex setup on this Mac

Run this once in Terminal. The installer copies the workflow to `~/.agents/skills/git-inbox` and adds a short section to `~/.codex/AGENTS.md`. It preserves unrelated instructions and stops if it encounters a conflicting installation or a global override file. It does not change sandbox or Git settings.

```sh
python3 ~/ai-repos/my-helpers/git-inbox/Install-Git-Inbox.command
```

Use `--check` to compare both installed files and the skill metadata against this copy without changing them. For an existing thread, send the following message once.

> Read ~/.codex/AGENTS.md and ~/.agents/skills/git-inbox/SKILL.md now. Use the Git Inbox workflow for this task, preserving the current scope and approvals.

The setup applies to local sessions that can read those paths. For another machine or an isolated session, first check whether the Mac helper and queue are reachable. Use the header copy button for the standalone instructions if needed.

## Review local branches

Quit any earlier version before opening 0.8. The copy icon in the header copies a short instruction to paste into a session. [THREADS.md](THREADS.md) includes the commands for creating a review, grouping repositories and sending or resolving a notice. Each session needs access to the scripts and queues on the same Mac. Git Inbox cannot observe other conversations automatically or give them Git permissions.

1. In **Git requests**, inspect the thread and repository names before choosing **Review branches…**. Git may run helpers configured in those repositories. Check the description, branch names and commit list. Click a commit for its patch or **Files changed** for the combined effect of that branch on local main. Automatic submodule updates are listed under the primary. **Preview HISTORY.md** shows the entry that will be appended.
2. Choose **Merge into main** or **Merge all into main** to apply the review locally. A clean checkout on the proposed branch switches to main. Optional **Delete merged local branches** runs after the whole group succeeds. Protected names, moved branches and branches checked out elsewhere are kept. Declining a request leaves the repositories untouched.
3. The primary receives one dated HISTORY.md entry with the thread label, description, repositories, branch names, short hashes and commit subjects. A new file starts with a History heading. Existing text is preserved. Git Inbox makes a primary merge commit or a history and pointer commit for a primary already on main. Components fast-forward when possible. A diverged component gets a two-parent merge. GitHub publication is a separate workflow.

The review pins local main and source commits for up to 32 repositories. A preview may write Git objects. Approval repeats the review and checks for conflicts, local edits and checkout collisions before it starts moving branches. Keep checkouts idle during approval. Cross-repository merges are sequential and cannot be atomic. If a later operation fails, check completed merges and checkout state before submitting a new request. No branches are deleted after a partial merge. The app avoids bypassing commit hooks for generated commits by declining repositories with those hooks. A preview command is limited to 4 MiB and grouped patches to 32 MiB.

## Review a clone or existing bundle

A thread that cannot write Git metadata in the original checkout can submit committed changes using `inbox.py review TARGET --from-clone COPY` or `--bundle FILE` with the same thread, title and description fields. See [THREADS.md](THREADS.md) for complete commands. The helper copies a snapshot to the selected inbox. An update in the clone requires another submission. Keep the original clone until the review is complete.

**Review bundle…** verifies the archive digest and Git prerequisites, builds the preview in a temporary object directory and displays the commit list and patches. A single bundle offers two independent choices.

- **Save as local branch** imports the reviewed commits on a fresh `git-inbox/import-…` branch. It keeps the original checkout on main and leaves its files and staging area alone. The review closes. A subsequent merge needs another review using the new branch.
- **Merge into main** or **Merge and reconcile matching local edits** performs the local merge, including the history entry. Git Inbox leaves the source clone and any branches in it untouched. Groups can mix bundles and local branches.

Use a target checkout on local main. The app requires a reviewable merge, including common history and no committed merge conflicts, before presenting either choice. Resolve conflicts in the clone first. Single-ref bundles are limited to 128 MiB in total per request. The ordinary diff size limits also apply. Approved imports can leave unreferenced objects if a later step fails. The inbox retains the bundle files alongside their requests and receipts. They contain the actual Git objects, so keep the inbox private. After completion, remove matching request, result and bundle files together if clearing local history. The temporary inbox is unsuitable for long-term storage.

Run `python3 inbox.py ping` or `python3 inbox.py ping --shared` from this folder to check the running version and confirm which queue it can see. A running app normally answers within three seconds when idle.

## Reconcile matching local edits

When the original checkout already contains the work submitted from a clone, reopen the existing review in version 0.8. Look for the file count and the matching commit. **Remaining changes** shows the delta from that snapshot to the submitted tip. **Preview HISTORY.md** shows the additional history entry. **Files changed** still compares against committed main.

Choose **Merge and reconcile matching local edits** to approve the local merge. Git Inbox rechecks the request, index, checkout and incoming objects, then verifies the files again before updating them. A private index starts at the matching revision so only the remaining changes and history need to be applied. Keep the checkout idle. The app verifies the result before advancing main.

This option requires a single branch or bundle based on local main, with main checked out and no staged changes. The entire set of project files and executable flags must match one of the latest 64 incoming first-parent commits. The comparison covers new and deleted files and incoming paths that Git ignores locally. Unrelated ignored build artifacts are left alone. Extra non-ignored files, symlinks, nested submodules, hidden or split indexes and large comparisons can prevent a match. For a bundle, **Save as local branch** remains available when edits need separate handling.

The decision receipt records the recovery directory inside the target's Git metadata. It contains the original index, a binary patch and recovery instructions. A local ref under `refs/git-inbox/backups/` keeps the exact matching commit reachable. If an update fails, inspect the checkout and recovery directory before retrying. The app never pushes these backups.

## Thread notices

**Needs attention** lists the supplied thread label, request time and what the thread needs. **Acknowledge** clears a notice. The thread can also resolve it. Reply and grant any access in the originating conversation or application. The clock shows recent outcomes. The app checks the two local queues every three seconds while idle. Thread labels are supplied by the sender. Anyone with write access to the queue can submit a request. Messages, descriptions and decisions are stored as plaintext in paired `.inbox` and `.inbox.result` files. Avoid sensitive information. The temporary queue may be cleared by macOS.

## Run a group of component pushes

From an umbrella repository with committed submodule revisions, give the helper the explicit paths to publish. Use this example only for a fresh batch, when the selected components and their umbrella are ahead of the cached origin branches.

```sh
python3 ~/ai-repos/my-helpers/git-inbox/request-batch.py core rix rix-bridge
```

Keep the helper running until the umbrella dry run appears. It only creates proposals. No network operations run without your approval in the app.

1. Choose **Review all…**. Check the repository, destination, branch and commits for each row. **Diff** opens a single patch.
2. Choose **Run all dry runs**. Each test runs sequentially. A successful test verifies that GitHub’s branch stayed put. Finish the whole group before publishing.
3. Review the live group separately. Choose **Approve all pushes** only if you want to publish every displayed component. A push can still fail even if its dry run passed. Earlier successful pushes stay published.
4. The helper waits for a verified receipt for every component before requesting the umbrella dry run. Its live push has a separate approval.

**Stop after this repository** leaves the unprocessed tickets waiting. Each completed operation has its own history entry. A changed ticket, branch, destination or unexpected Git result stops the group. Check GitHub before retrying an interrupted push. If the helper is interrupted, check the receipts before making any new requests. Keep the group’s `.gitbatch` file, tickets and receipts together until the batch is finished.

The helper groups 2–64 distinct component destinations by exact dry-run ticket IDs. It uses the primary queue. It checks that each current component revision matches the umbrella’s committed pointer and that every push is a fast-forward from the local tracking branch. Other requests and the umbrella stay outside the group.

## Sync a repository

Choose **Sync a repository…** in the menu bar and select the root folder of a trusted repository under `~/ai-repos`. You can also ask an assistant to queue a sync. Quit any earlier version and open the new app once after upgrading. Check that the tray shows 0.8.

1. Choose **Review** and check the branch and destination. **Fetch from GitHub** updates only the matching `origin` tracking branch. It downloads no submodules or tags, performs no pruning and leaves the checkout and index in place. The receipt shows the number of commits ahead and behind.
2. If new commits are available, review the incoming commits and their combined diff. A clean branch can fast-forward or merge. Conflicting committed changes stop the review and show the paths. If the branch can fast-forward but has local edits, **Update and keep my edits** previews how the staged and unstaged changes will look after the update.
3. If both histories advanced and you have local changes, **Create separate merge branch** builds a two-parent commit from the reviewed Git trees on a local `git-inbox/merge-…` branch. It never checks out that branch or stages your edits. The preview uses `git merge-tree --write-tree`. The isolated commit uses `git commit-tree` and requires the standard commit/merge hooks to be absent. A repeat sync can reuse a verified merge with identical parents and tree.
4. If there are commits to publish, review the proposed destination, commits and diff. Choose **Run dry run only**. A successful fast-forward test against the expected remote queues a separate live push. A rejection or a changed remote stops the sequence.
5. **Approve push to GitHub** publishes only the displayed revision to the displayed branch. Git Inbox checks the remote again immediately before and after pushing. It never force-pushes. After an isolated push, the local checkout remains at its original revision. The temporary branch stays available locally and is never published as a new branch. Guided sync queues a separate review to bring the original branch up to date while retaining local edits. You can also start a fresh sync later.

You can dismiss a pending step to stop. Nothing rolls back previously approved steps. To resume, start another sync. An interrupted push may have reached GitHub, so fetch again before retrying. If Git reports an unfinished operation, resolve it outside Git Inbox. The app never stashes, resets, rebases or cleans up worktrees.

The sync workflow expects a local branch with at least one commit and the same branch name on origin. This build supports direct, matching GitHub SSH fetch and push URLs for the three configured owners. The repository picker and the request script use the same queue. Start a fresh sync if the branch or destination changes.

## Updating with local edits

The app uses disposable indexes and two Git three-way merges to carry staged and unstaged edits forward separately. An identical upstream change can disappear from the diff. Git Inbox leaves untracked files and submodule checkouts in place. A parent update may change submodule pins, so inspect the submodules separately. A conflicting edit or a file blocking an incoming path stops the preview. Resolve the reported paths separately, then request a fresh review.

On approval the app rechecks the plan and saves the old index, staged and unstaged binary patches, and recovery instructions under `inbox-<UUID>` inside the repository's Git directory. The receipt identifies the folder. Untracked files and nested repository contents aren't included in those patches. Keep a separate backup of important work and pause other writers while applying an update. This feature requires Git with `merge-tree --write-tree --merge-base` support.

## Requests from other sessions

From the root of a trusted repository under `~/ai-repos`, on this Mac under your account, run one of the following.

```sh
python3 ~/ai-repos/my-helpers/git-inbox/request.py sync . --shared
python3 ~/ai-repos/my-helpers/git-inbox/request.py commit . --shared -m 'Describe the change' -- README.md
```

The helper needs read access to Git and the repository, plus write access to the queue. Without `--shared`, it tries the workspace queue first and falls back on a permissions or read-only error. With `--shared`, it goes directly to `/tmp/git-inbox-<username>` (on this Mac, `/tmp/git-inbox-jostylr`). macOS also calls this `/private/tmp/git-inbox-jostylr`. Both the helper and app reject a symlink, another owner's directory or permissions other than 0700 for the shared inbox.

The menu marks these requests **Shared inbox**. Receipts and subsequent review steps stay in the originating folder. No listening port is needed. The folder is private to the account, but other processes running under that account can submit proposals. Check each request before approval. The system can clear temporary files, including receipts, during restarts or cleanup. Sessions on a different machine or with an isolated temporary filesystem cannot use this route.

## Ask an assistant to send a request

> For this change, queue a local commit through ~/ai-repos/my-helpers/git-inbox/request.py. Include only the files you changed and a meaningful message. Leave approval to me. Report the request ID. Do not push.

To check GitHub access after a local commit, request a push with `--dry-run`. Publishing requires a separate push request without that flag. Future chats need this instruction or a project rule. The app doesn't intercept failed Git commands.

## Examples

Run the script in a trusted project. Paths after the repository name are relative to that repo. The script expands directories into a fixed list of changed files. With `--all`, review the entire file list carefully, including untracked files. A renamed file may need both its old and new paths.

```sh
tool=~/ai-repos/my-helpers/git-inbox/request.py
"$tool" commit ~/ai-repos/my-helpers/skyscene -m 'Clarify capture controls' -- README.md
"$tool" commit ~/ai-repos/my-helpers/skyscene --all -m 'Initial SkyScene prototype'
# Guided sync queues each follow-up for separate approval
"$tool" sync ~/ai-repos/ratmath
# Standalone operations stop after the selected step
"$tool" fetch ~/ai-repos/ratmath
"$tool" merge ~/ai-repos/ratmath
"$tool" push ~/ai-repos/ratmath-worlds --dry-run
# Only to request a separate live push for approval
"$tool" push ~/ai-repos/ratmath-worlds
```

These are independent examples. Submitting a request writes a ticket and prints its path. It does not stage, commit or push. Requests survive app restarts. The history button shows recent decisions. An adjacent `.json.result` file records the outcome for the requesting process. Receipts are informational, never permission to do anything else. The queue contains filenames, messages, branch names and hashes. It does not store the preview. Delete old ticket and result pairs together if you want to clear history.

## What approval means

- **Review** computes a local preview. Trust the repository before clicking. Normal Git configuration, filters and hooks can run programs on your Mac. Anyone who can write in the queue can propose an operation. The app doesn't authenticate the sender. Review the actual repository, files, destination and diff. Binary changes appear by name and are not visually inspected by the app.
- **Approve local commit** stages the named files and commits them locally. A disposable index builds the preview, which can write Git objects while leaving your real staging area intact. Review shows current file contents, which can differ from when the ticket was created. Changes after review, a new HEAD, other staged work, partial staging or an unfinished Git operation can block approval. If a commit fails after staging, inspect the index. Git Inbox never resets it. Avoid concurrent Git operations while approving.
- **Run dry run only** checks the remote branch over SSH, runs `git push --dry-run --porcelain` on the reviewed commit, then verifies that the remote branch still has the same revision. Git skips pre-push hooks for this test. A successful simulation cannot guarantee acceptance by server-side rules, hooks or branch protection. This request cannot publish anything. Git Inbox 0.1 ignores this request type as invalid. Reopen version 0.2 or later to process it.
- **Approve push to GitHub** pushes the reviewed commit to the same branch on origin. It requires an existing local tracking ref, a fast-forward relative to that ref, and matching direct SSH fetch and push URLs under jostylr, ratmath or arts-and-ideas-sudbury-school. The preview uses your cached origin ref and never fetches. GitHub can still reject a push. This app uses the Mac's noninteractive SSH environment with strict host-key checking. It has no built-in credentials. No force push, automatic tag following, submodule publishing or pull is offered.
- **Dismiss** records a decision without changing the repo. A changed branch or stale proposal needs a fresh request.

For individual commit tickets, commit a submodule first and request the parent's pointer change separately. For grouped branch reviews Git Inbox updates direct submodule pointers in the primary. The app supports attached branches under `~/ai-repos`, up to 1,000 files per request and 4 MiB per preview command. First commits work without a remote. Initial remote setup and resolving conflicts are outside its scope.

## Build and test

Requires macOS 13 or newer, Xcode command-line tools and Python 3 for the request helper. There are no external package dependencies.

```sh
scripts/build.sh
scripts/test.sh
scripts/test-reviews.sh
scripts/test-ui.sh
```

The integration tests use disposable local repositories under `.build` and check dry runs against a local bare repository. They also push to a private temporary bare repository and verify the destination. Tests never contact GitHub. The UI smoke test renders sample views and checks both queues, receipts and directory safety using disposable folders. The Python tests simulate a workspace write denial and check the fallback.
