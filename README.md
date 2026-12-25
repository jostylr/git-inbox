# Git Inbox

Git Inbox 0.12 is a macOS menu bar app for reviewing local Git work, syncing a checkout with GitHub and receiving requests from coding assistants. Review a branch or bundle, inspect individual commits and diffs, merge a multi-repository change with its primary last, or ask a thread for more information. The red count shows threads needing attention. The yellow count shows Git requests.

Use **Open in a larger window** (the diagonal arrows in the top right) to inspect the current queue, review, diff or live output in a resizable window. The window remembers its size and position. Both views share one selection and the same operations. Close the window with ⌘W to keep Git Inbox running in the menu bar.

## Get started

Requires macOS 13 or later, Git at `/usr/bin/git` and Python 3 for the optional helpers. Install current Xcode or the Command Line Tools for the Git and Swift tools. Use a recent Git version with `git merge-tree --write-tree` support. For source builds, run these commands in the source folder.

```sh
scripts/build.sh
open build/GitInbox.app
```

The local build is ad hoc signed for this Mac. Move the app to its final location before enabling Codex integration. Quit any earlier copy. Click the tray icon.

1. Use **Add folders…** to select one or more trusted parent folders or individual repositories. A parent includes all checkouts below it. Choose non-overlapping folders. Settings are stored in `~/.config/git-inbox/settings.json`. The original 0.9 folder and allowed owners carry over automatically.
2. For GitHub operations enter your GitHub username and any trusted organization names, separated by commas. An empty list enables local work only. Configure GitHub SSH and verify its host key separately. Use a single matching fetch and push URL such as `git@github.com:example-org/project.git`. Only use trusted repositories, since Git can run their configured helpers.
3. Optionally select **Install or update Codex instructions**. This adds a managed section to `~/.codex/AGENTS.md` and installs the workflow under `~/.agents/skills/git-inbox`. Unrelated instructions stay intact. The installer recognizes unmodified 0.8 and 0.11.1 guidance and refuses conflicting customizations. Run setup again if you move the app.
4. Save settings. The gear button reopens setup. Run `python3 -B "$D/inbox.py" ping` to verify communication after defining the helper location below. The app must stay open. It installs no login item, background service, Git hooks or global Git settings.

The app checks each folder’s queues every three seconds and shows one combined inbox. The folder name distinguishes same-named repositories. To stop watching a folder, click its minus button and save settings. No repository, ticket or history is deleted. Add the folder again to resume. A grouped review that references a removed folder cannot run.

Parent folders use `<folder>/tmp/git-inbox`. Directly selected repositories use `~/.config/git-inbox/queues/<folder ID>` to avoid changing the checkout. Each folder also has a private temporary queue. No Git operations run just because a request appears. For a linked worktree or submodule, choose a parent folder that also covers its Git metadata.

## Follow a running operation

Open the menu while Git is working to see the current command, elapsed time and scrolling output. For a batch, the clock covers the whole operation. **Pause output** freezes the text so you can scroll and copy it while Git continues. **Resume live output** catches up. Afterward, the terminal button in the footer opens **Last Git output**.

During a push, a pre-push hook can run tests before Git transfers anything. Git Inbox recognizes Playwright list and line output, TAP results and Node test checkmarks. It shows counts and the latest test name when available. The bar appears when the runner reports a total. Quiet or buffered hooks may leave only the command and clock changing. Test counts describe the runner’s output. Git’s exit status and the remote verification still determine the push result.

The display keeps the last 120 lines in memory until the next operation or quit. Long lines are shortened. Git Inbox omits internal diffs and command arguments from this display. Hooks can print sensitive text, so check before sharing it. The live log is never added to approval receipts.

## Command-line helpers

Use one of these definitions for the examples. Substitute your actual app path or run from the source directory.

```sh
D="/Applications/GitInbox.app/Contents/Resources/Helpers"
# Or, from a source checkout
D="$PWD"
# Or, after installing the Codex instructions
D=$(cat "$HOME/.agents/skills/git-inbox/helpers-path")
```

To install optional guidance manually, run `python3 -B "$D/Install-Git-Inbox.command"`. Append `--check` to verify an existing installation without writing. For a thread already in progress, ask it to reread `~/.codex/AGENTS.md` and `~/.agents/skills/git-inbox/SKILL.md`. The copy button in the header also provides instructions for a single session. [THREADS.md](THREADS.md) covers reviews, grouping and notifications. Each session needs access to the helpers and queues on the same Mac.

## Withdraw or replace pending reviews

A submitting thread can withdraw a branch or bundle review with `inbox.py retract UUID --reason "Reason"`. To replace it, use `inbox.py supersede UUID TARGET` followed by the usual review options, or add `--supersede UUID` to `review`. Keep the same primary repository and thread label. The original queue holds the replacement even when the first submission used the shared queue. [Examples for threads](THREADS.md#retract-or-supersede-a-review) cover both commands.

**Recent decisions** retains the earlier request’s outcome. A replacement shows the earlier ID and requires its own approval. A preview of a withdrawn request closes on refresh. The app locks the review while applying a decision. The helper refuses a busy or closed review. Neither command changes repositories or removes old bundles. Merges, saved branches and declines stay recorded. Notices still use `resolve`. Git operation tickets such as pushes use **Dismiss**.

The Mac account controls access to these queues. Thread labels help catch mistakes but do not authenticate a sender. Anyone with write access to a queue can affect its pending requests.

## Review local branches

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

When the original checkout already contains the work submitted from a clone, reopen the existing review in Git Inbox. Look for the file count and the matching commit. **Remaining changes** shows the delta from that snapshot to the submitted tip. **Preview HISTORY.md** shows the additional history entry. **Files changed** still compares against committed main.

Choose **Merge and reconcile matching local edits** to approve the local merge. Git Inbox rechecks the request, index, checkout and incoming objects, then verifies the files again before updating them. A private index starts at the matching revision so only the remaining changes and history need to be applied. Keep the checkout idle. The app verifies the result before advancing main.

This option requires a single branch or bundle based on local main, with main checked out and no staged changes. The entire set of project files and executable flags must match one of the latest 64 incoming first-parent commits. The comparison covers new and deleted files and incoming paths that Git ignores locally. Unrelated ignored build artifacts are left alone. Git Inbox leaves a nested repository alone when it is checked out cleanly at the same recorded commit in local main and every compared revision. It checks the nested checkout directly, including when its .gitmodules entry is missing. Changed pins, missing or dirty nested checkouts, extra non-ignored files, symlinks, hidden or split indexes and large comparisons can prevent a match. For a bundle, **Save as local branch** remains available when edits need separate handling.

The decision receipt records the recovery directory inside the target's Git metadata. It contains the original index, a binary patch and recovery instructions. A local ref under `refs/git-inbox/backups/` keeps the exact matching commit reachable. If an update fails, inspect the checkout and recovery directory before retrying. The app never pushes these backups.

## Thread notices

**Needs attention** lists the supplied thread label, request time and what the thread needs. **Acknowledge** clears a notice. The thread can also resolve it. Reply and grant any access in the originating conversation or application. The clock shows recent outcomes. The app checks each configured queue every three seconds while idle. Thread labels are supplied by the sender. Anyone with write access to the queue can submit a request. Messages, descriptions and decisions are stored as plaintext in paired `.inbox` and `.inbox.result` files. Avoid sensitive information. The temporary queue may be cleared by macOS.

## Run a group of component pushes

From an umbrella repository with committed submodule revisions, give the helper the explicit paths to publish. Use this example only for a fresh batch, when the selected components and their umbrella are ahead of the cached origin branches.

```sh
python3 -B "$D/request-batch.py" core calendar
```

Keep the helper running until the umbrella dry run appears. It only creates proposals. No network operations run without your approval in the app.

1. Choose **Review all…**. Check the repository, destination, branch and commits for each row. **Diff** opens a single patch.
2. Choose **Run all dry runs**. Each test runs sequentially. A successful test verifies that GitHub’s branch stayed put. Finish the whole group before publishing.
3. Review the live group separately. Choose **Approve all pushes** only if you want to publish every displayed component. A push can still fail even if its dry run passed. Earlier successful pushes stay published.
4. The helper waits for a verified receipt for every component before requesting the umbrella dry run. Its live push has a separate approval.

**Stop after this repository** leaves the unprocessed tickets waiting. Each completed operation has its own history entry. A changed ticket, branch, destination or unexpected Git result stops the group. Check GitHub before retrying an interrupted push. If the helper is interrupted, check the receipts before making any new requests. Keep the group’s `.gitbatch` file, tickets and receipts together until the batch is finished.

The helper groups 2–64 distinct component destinations by exact dry-run ticket IDs. It uses the primary queue. It checks that each current component revision matches the umbrella’s committed pointer and that every push is a fast-forward from the local tracking branch. Other requests and the umbrella stay outside the group.

## Sync a repository

Choose **Sync** under **Recently merged** for a checkout on main, or **Sync a repository…** to choose a trusted repository and sync its current branch. Recent shortcuts come from successful merge receipts. They survive restarts, appear in component-first order and do not count as pending requests.

With several folders, choose a folder from **Sync a repository…** first. A successful sync shows **Synced** with the repository and branch, and a result beside its main shortcut. These labels describe the last operation in this session. Use Sync again to recheck. **No remote configured** means the repository has no remote. If it has another remote but lacks origin, the app reports that separately.

**Sync authorizes both directions for the selected branch.** It fetches one branch without tags, pruning or submodule fetches. It reports the ahead and behind counts and stops when both tips match.

- Only GitHub is ahead and the checkout is clean. Git Inbox fast-forwards the local branch.
- Only the local branch is ahead and the checkout is clean. Git Inbox simulates the push, checks the destination and revisions, pushes all outgoing commits and verifies the remote tip. Changed submodule pointers require review so components can be published first.
- Both sides advanced or there are local changes. Git Inbox opens the next preview with the preceding result. A conflict, stale request or failed check stops automatic progress. No automatic approval survives a restart.

**Fetch** updates the tracking branch without changing the checked-out files. **Pull only** fetches and fast-forwards a clean checkout when only origin is ahead. It never publishes or merges divergent histories. Threads can request either separately.

### Step by step

1. For a queued sync choose **Review** and **Fetch step by step**. Check the branch and destination. Each subsequent approval opens the following preview with the last result. Standalone dry runs always stop after the test.
2. If new commits are available, review the incoming commits and their combined diff. A clean branch can fast-forward or merge. Conflicting committed changes stop the review and show the paths. If the branch can fast-forward but has local edits, **Update and keep my edits** previews how the staged and unstaged changes will look after the update.
3. If both histories advanced and you have local changes, **Create separate merge branch** builds a two-parent commit from the reviewed Git trees on a local `git-inbox/merge-…` branch. It never checks out that branch or stages your edits. The preview uses `git merge-tree --write-tree`. The isolated commit uses `git commit-tree` and requires the standard commit/merge hooks to be absent. A repeat sync can reuse a verified merge with identical parents and tree.
4. If there are commits to publish, review the proposed destination, commits and diff. Choose **Run dry run only**. A successful fast-forward test against the expected remote queues a separate live push. A rejection or a changed remote stops the sequence.
5. **Approve push to GitHub** publishes only the displayed revision to the displayed branch. Git Inbox checks the remote again immediately before and after pushing. It never force-pushes. After an isolated push, the local checkout remains at its original revision. The temporary branch stays available locally and is never published as a new branch. Guided sync queues a separate review to bring the original branch up to date while retaining local edits. You can also start a fresh sync later.

You can dismiss a pending step to stop. Nothing rolls back previously approved steps. To resume, start another sync. An interrupted push may have reached GitHub, so fetch again before retrying. If Git reports an unfinished operation, resolve it outside Git Inbox. The app never stashes, resets, rebases or cleans up worktrees.

The sync workflow expects a local branch with at least one commit and the same branch name on origin. This build supports direct, matching GitHub SSH fetch and push URLs for owners in Settings. The repository picker and the request script use the same queue. Start a fresh sync if the branch or destination changes.

## Updating with local edits

The app uses disposable indexes and two Git three-way merges to carry staged and unstaged edits forward separately. An identical upstream change can disappear from the diff. Git Inbox leaves untracked files and submodule checkouts in place. A parent update may change submodule pins, so inspect the submodules separately. A conflicting edit or a file blocking an incoming path stops the preview. Resolve the reported paths separately, then request a fresh review.

On approval the app rechecks the plan and saves the old index, staged and unstaged binary patches, and recovery instructions under `inbox-<UUID>` inside the repository's Git directory. The receipt identifies the folder. Untracked files and nested repository contents aren't included in those patches. Keep a separate backup of important work and pause other writers while applying an update. This feature requires Git with `merge-tree --write-tree --merge-base` support.

## Requests from other sessions

From the root of a trusted repository inside any configured repository folder, on this Mac under your account, run one of the following.

```sh
python3 -B "$D/request.py" sync . --shared
python3 -B "$D/request.py" commit . --shared -m 'Describe the change' -- README.md
```

The helper needs read access to Git and the repository, plus write access to the queue. Without `--shared`, it tries the workspace queue first and falls back on a permissions or read-only error. With `--shared`, it goes directly to a private per-user inbox under `/tmp`. Custom repository folders use a suffix derived from the folder path. Both the helper and app reject a symlink, another owner's directory or permissions other than 0700 for the shared inbox.

The menu marks these requests **Shared inbox**. Receipts and subsequent review steps stay in the originating folder. No listening port is needed. The folder is private to the account, but other processes running under that account can submit proposals. Check each request before approval. The system can clear temporary files, including receipts, during restarts or cleanup. Sessions on a different machine or with an isolated temporary filesystem cannot use this route.

## Ask an assistant to send a request

> For this change, queue a local commit through Git Inbox. Include only the files you changed and a meaningful message. Leave approval to me. Report the request ID. Do not push.

To check GitHub access after a local commit, request a push with `--dry-run`. Publishing requires a separate push request without that flag. Future chats need this instruction or a project rule. The app doesn't intercept failed Git commands.

## Examples

Run the script in a trusted project. Paths after the repository name are relative to that repo. The script expands directories into a fixed list of changed files. With `--all`, review the entire file list carefully, including untracked files. A renamed file may need both its old and new paths.

```sh
tool="$D/request.py"
python3 -B "$tool" commit . -m 'Clarify controls' -- README.md
python3 -B "$tool" commit . --all -m 'Initial prototype'
# Two-way sync can publish local commits
python3 -B "$tool" sync .
# Standalone operations
python3 -B "$tool" fetch .
python3 -B "$tool" pull .
python3 -B "$tool" merge .
python3 -B "$tool" push . --dry-run
# Only to request a separate live push for approval
python3 -B "$tool" push .
```

These are independent examples. Submitting a request writes a ticket and prints its path. It does not stage, commit or push. Requests survive app restarts. The history button shows recent decisions. An adjacent `.json.result` file records the outcome for the requesting process. Receipts are informational, never permission to do anything else. The queue contains filenames, messages, branch names and hashes. It does not store the preview. Delete old ticket and result pairs together if you want to clear history.

## What approval means

- **Review** computes a local preview. Trust the repository before clicking. Normal Git configuration, filters and hooks can run programs on your Mac. Anyone who can write in the queue can propose an operation. The app doesn't authenticate the sender. Review the actual repository, files, destination and diff. Binary changes appear by name and are not visually inspected by the app.
- **Approve local commit** stages the named files and commits them locally. A disposable index builds the preview, which can write Git objects while leaving your real staging area intact. Review shows current file contents, which can differ from when the ticket was created. Changes after review, a new HEAD, other staged work, partial staging or an unfinished Git operation can block approval. If a commit fails after staging, inspect the index. Git Inbox never resets it. Avoid concurrent Git operations while approving.
- **Run dry run only** checks the remote branch over SSH, runs `git push --dry-run --porcelain` on the reviewed commit, then verifies that the remote branch still has the same revision. Git skips pre-push hooks for this test. A successful simulation cannot guarantee acceptance by server-side rules, hooks or branch protection. This request cannot publish anything. Git Inbox 0.1 ignores this request type as invalid. Reopen version 0.2 or later to process it.
- **Approve push to GitHub** pushes the reviewed commit to the same branch on origin. It requires an existing local tracking ref, a fast-forward relative to that ref, and matching direct SSH fetch and push URLs for an allowed owner. The preview uses your cached origin ref and never fetches. GitHub can still reject a push. This app uses the Mac's noninteractive SSH environment with strict host-key checking. It has no built-in credentials. No force push, automatic tag following, or automatic submodule publishing is offered.
- **Dismiss** records a decision without changing the repo. A changed branch or stale proposal needs a fresh request.

For individual commit tickets, commit a submodule first and request the parent's pointer change separately. For grouped branch reviews Git Inbox updates direct submodule pointers in the primary. The app supports attached branches inside any configured repository folder, up to 1,000 files per request and 4 MiB per preview command. First commits work without a remote. Initial remote setup and resolving conflicts are outside its scope.

## Build and test

Requires macOS 13 or newer, Xcode command-line tools and Python 3 for the request helper. There are no external package dependencies.

```sh
scripts/build.sh
scripts/test.sh
scripts/test-reviews.sh
scripts/test-ui.sh
```

The integration tests use disposable local repositories under `.build` and check dry runs against a local bare repository. They also push to a private temporary bare repository and verify the destination. Tests never contact GitHub. The UI smoke test renders sample views and checks both queues, receipts and directory safety using disposable folders. The Python tests simulate a workspace write denial and check the fallback.

The [source on GitHub](https://github.com/jostylr/git-inbox) is available under the [MIT License](LICENSE). See [RELEASE.md](RELEASE.md) for macOS app distribution.
