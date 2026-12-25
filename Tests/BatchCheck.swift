import AppKit
import Foundation

@main struct BatchCheck {
  @MainActor static func main() async throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: fm.currentDirectoryPath)
    precondition(root.lastPathComponent.hasPrefix("batch-test-"))
    let dir = root.appendingPathComponent("queue")
    let box = Inbox(queue: dir)
    func run(_ plan: BatchReview? = nil) async throws {
      guard let g = box.groups.first else { throw Issue("Missing group: " + box.warning) }
      box.startGroup(g, approved: plan)
      while box.busy {
        let state = box.activity.snapshot()
        if state.tests.completed == 1 && state.elapsed != "0:00" {
          precondition(state.command == "git push" && state.tests.total == 2)
          precondition(state.output.contains("draws the sky"))
          try Data().write(to: root.appendingPathComponent("repos/sample/one/.git/observed"))
        }
        try await Task.sleep(nanoseconds: 50_000_000)
      }
    }
    func review() async throws -> BatchReview {
      try await run()
      guard let plan = box.batchReview else { throw Issue(box.error) }
      return plan
    }
    var ids = [String]()
    let urls = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter {
      $0.pathExtension == "json"
    }
    let tickets = try urls.map { try Ticket.read($0) }.sorted {
      $0.proposal.repo < $1.proposal.repo
    }
    for t in tickets { ids.append(t.id) }
    let manifest = dir.appendingPathComponent(UUID().uuidString + ".gitbatch")
    try JSONEncoder().encode(BatchManifest(ids: ids)).write(to: manifest)
    box.refresh()
    precondition(box.groups.count == 1 && box.groups.first?.count == 3)
    let snapshot = try await review()
    let second = tickets[1].url
    let original = try Data(contentsOf: second)
    try (original + Data([32])).write(to: second)
    try await run(snapshot)
    precondition(box.history.count == 1 && !box.error.isEmpty && box.groups.isEmpty)
    print("PASS stops on ticket replacement after first success")
    try original.write(to: second)
    box.refresh()
    let retry = try await review()
    precondition(retry.group.count == 2 && retry.group.completed == 1)
    try await run(retry)
    guard box.history.count == 3 && box.groups.isEmpty else { throw Issue(box.error) }
    for t in tickets {
      let p = t.proposal
      let remote = try Repository(p).line(["ls-remote", "--refs", "origin", "refs/heads/main"])
      precondition(remote.hasPrefix(p.expectedBase!))
      try box.enqueue(
        Proposal(
          repo: p.repo, branch: p.branch, head: p.head, message: "", action: .push, files: [],
          guided: false, expectedBase: p.expectedBase, expectedTarget: p.expectedTarget))
    }
    let live = try await review()
    precondition(live.group.live && live.group.count == 3)
    print("PASS dry runs leave remote branches unchanged and live approval is separate")
    try await run(live)
    guard box.history.count == 6 && box.pending.isEmpty && box.groups.isEmpty else {
      throw Issue(box.error)
    }
    for t in tickets {
      let remote = try Repository(t.proposal).line([
        "ls-remote", "--refs", "origin", "refs/heads/main",
      ])
      precondition(remote.hasPrefix(t.proposal.head))
    }
    let output = box.activity.snapshot()
    precondition(output.output.contains("opens a tour") && output.tests.total == nil)
    precondition(box.history.allSatisfy { !$0.result.contains("draws the sky") })
    print("PASS live pre-push output, elapsed time, per-repo test counts and unchanged receipts")
    print("PASS three local fixture pushes and receipts")
    // Exercise the same async paths used by the review, commit and merge buttons.
    let branches = Inbox(queue: root.appendingPathComponent("reviews"))
    guard let thread = branches.requests.first else { throw Issue("Missing review") }
    func idle() async throws {
      while branches.busy { try await Task.sleep(nanoseconds: 25_000_000) }
      if !branches.error.isEmpty { throw Issue(branches.error) }
    }
    branches.openThread(thread)
    try await idle()
    guard let proposed = branches.mergePlan else { throw Issue("Missing plan") }
    precondition(proposed.branches.count == 2 && proposed.count == 2)
    branches.showCommit(proposed.primary, proposed.primary.commits[0])
    try await idle()
    precondition(branches.threadDiff?.contains("+primary change") == true)
    branches.threadDiff = nil
    branches.deleteSources = true
    branches.openThread(thread, approval: proposed)
    try await idle()
    precondition(branches.atHome && branches.gitCount == 0 && branches.history.count == 1)
    precondition(branches.recentMerges.map(\.name) == ["first", "primary"])
    precondition(Inbox(queue: branches.queue).recentMerges == branches.recentMerges)
    print("PASS recent merges survive restart in component-first order")
    print("PASS review to commit patch to grouped merge in the app model")
    let packages = Inbox(queue: root.appendingPathComponent("packaged"))
    guard let packed = packages.requests.first else { throw Issue("Missing bundle") }
    packages.openThread(packed)
    while packages.busy { try await Task.sleep(nanoseconds: 25_000_000) }
    guard let submitted = packages.mergePlan else { throw Issue(packages.error) }
    precondition(submitted.primary.diff.contains("packaged text"))
    packages.openThread(packed, approval: submitted, saveOnly: true)
    while packages.busy { try await Task.sleep(nanoseconds: 25_000_000) }
    guard packages.gitCount == 0, packages.notice.hasPrefix("Saved local branch") else {
      throw Issue(packages.error)
    }
    precondition(packages.recentMerges.isEmpty)
    print("PASS approved bundle save through the menu model")
    let matched = Inbox(queue: root.appendingPathComponent("matching"))
    guard let t = matched.requests.first else { throw Issue("Missing matching review") }
    matched.openThread(t)
    while matched.busy { try await Task.sleep(nanoseconds: 25_000_000) }
    guard let review = matched.mergePlan, review.matching != nil else {
      throw Issue("Expected match. " + matched.error)
    }
    matched.openThread(t, approval: review, reconcile: true)
    while matched.busy { try await Task.sleep(nanoseconds: 25_000_000) }
    guard matched.gitCount == 0, matched.notice.contains("Reconciled") else {
      throw Issue(matched.error)
    }
    print("PASS matching bundle approval, backup and receipt in app model")
    let quick = Inbox(queue: root.appendingPathComponent("quick"))
    func settle() async throws {
      while quick.busy { try await Task.sleep(nanoseconds: 25_000_000) }
      guard quick.error.isEmpty else { throw Issue(quick.error) }
    }
    func request(_ name: String, _ action: Action) async throws {
      let p = try Repository.syncProposal(name, requireMain: true)
      try quick.enqueue(
        Proposal(repo: name, branch: p.branch, head: p.head, message: "", action: action, files: [])
      )
      guard quick.pending.count == 1 && !quick.busy else {
        throw Issue("Expected one waiting request")
      }
      quick.run(quick.pending[0], sync: true)
      try await settle()
    }
    try await request("ahead", .pull)
    precondition(quick.notice.contains("No pull or push") && quick.pending.isEmpty)
    quick.startSync("ahead")
    try await settle()
    guard quick.notice.contains("Dry run passed · Pushed and verified") else {
      throw Issue(quick.notice)
    }
    quick.startSync("ahead")
    try await settle()
    precondition(
      quick.notice.hasPrefix("Synced · ahead · main") && quick.notice.contains("Up to date"))
    precondition(quick.syncFeedback[RepoLocation(root: Repository.root, name: "ahead")] == "Synced")
    quick.startSync("first")
    precondition(quick.error.contains("No remote configured") && quick.pending.isEmpty)
    print("PASS visible sync success and missing remote without a failed ticket")
    print("PASS pull-only never publishes, explicit sync tests and verifies a push, repeat is idle")
    try await request("behind", .fetch)
    precondition(quick.notice.contains("1 behind") && quick.pending.isEmpty)
    try await request("behind", .pull)
    precondition(quick.notice.contains("Updated main") && quick.pending.isEmpty)
    quick.startSync("incoming")
    try await settle()
    precondition(quick.notice.contains("Updated main") && quick.pending.isEmpty)
    print("PASS separate fetch, pull and automatic fast-forward")
    try await request("diverged", .pull)
    precondition(quick.notice.contains("1 ahead, 1 behind") && quick.pending.isEmpty)
    quick.startSync("diverged")
    try await settle()
    precondition(quick.review?.plan == .merge && quick.notice.contains("Both sides"))
    quick.run(quick.selected!, approved: quick.review!)
    try await settle()
    precondition(
      quick.selected?.proposal.action == .dryRun && quick.review != nil
        && quick.notice.contains("Updated main"))
    quick.run(quick.selected!, approved: quick.review!)
    try await settle()
    precondition(
      quick.selected?.proposal.action == .push && quick.review != nil
        && quick.notice.contains("Dry run passed"))
    quick.finish(quick.selected!, "Dismissed")
    print("PASS divergence opens merge, dry run and live previews in sequence without publishing")
    for name in ["dirty", "pins"] {
      quick.startSync(name)
      try await settle()
      precondition(quick.selected?.proposal.action == .dryRun && quick.review != nil)
      quick.finish(quick.selected!, "Dismissed")
    }
    print("PASS local edits and outgoing gitlinks pause before dry run")
    let stale = try Repository.syncProposal("replaced", requireMain: true)
    try quick.enqueue(stale)
    let requestToReplace = quick.pending[0]
    let changed = try Repository(stale).sync(ticket: requestToReplace, reviewed: nil) { progress in
      if progress.contains("Pushing and verifying") {
        try? Data("{}".utf8).write(to: requestToReplace.url, options: .atomic)
      }
    }
    precondition(changed.status.contains("Dry run passed") && changed.problem != nil)
    quick.refresh()
    print("PASS replaced sync ticket stops a live push after successful dry run")
    quick.startSync("wrong-branch")
    precondition(!quick.error.isEmpty && !quick.busy && quick.pending.isEmpty)
    print("PASS recent shortcut refuses a different checkout")

    let config = root.appendingPathComponent("user/.config/git-inbox/settings.json")
    let workspace = try Workspace.load(config)
    Workspace.current = workspace
    let multi = Inbox()
    guard multi.pending.count == 2, multi.requests.count == 1 else {
      throw Issue("Unexpected multi-folder queue " + multi.warning)
    }
    let labels = Set(multi.pending.map { multi.label($0.proposal.repo, in: $0.url) })
    precondition(labels == ["Team › sample", "Personal › sample"])
    let grouped = multi.requests[0]
    for t in multi.pending {
      let owner = try multi.folder(for: t.url.deletingLastPathComponent())
      let draft = owner.root.appendingPathComponent("sample/draft")
      try owner.root.lastPathComponent.write(to: draft, atomically: true, encoding: .utf8)
      multi.run(t)
      while multi.busy { try await Task.sleep(nanoseconds: 25_000_000) }
      guard multi.review?.detail.contains("+" + owner.root.lastPathComponent) == true else {
        throw Issue("Ticket used the wrong folder. " + multi.error)
      }
      try fm.removeItem(at: draft)
      multi.finish(t, "Dismissed")
    }
    print("PASS real helper tickets preview the correct same-name checkout")
    Workspace.current = Workspace(root: workspace.roots[1], owners: [])
    multi.folders = InboxFolder.configured()
    multi.refresh()
    multi.openThread(grouped)
    while multi.busy { try await Task.sleep(nanoseconds: 25_000_000) }
    precondition(multi.mergePlan == nil && multi.error.contains("no longer allowed"))
    multi.reset()
    Workspace.current = workspace
    multi.folders = InboxFolder.configured()
    multi.refresh()
    multi.openThread(grouped)
    while multi.busy { try await Task.sleep(nanoseconds: 25_000_000) }
    guard let plan = multi.mergePlan, plan.branches.count == 2 else { throw Issue(multi.error) }
    multi.openThread(grouped, approval: plan)
    while multi.busy { try await Task.sleep(nanoseconds: 25_000_000) }
    guard multi.gitCount == 0, multi.recentMerges.count == 2 else { throw Issue(multi.error) }
    precondition(
      multi.recentMerges.map { multi.label($0) } == ["Team › sample", "Personal › sample"])
    print(
      "PASS removed root blocks review, restoring it preserves requests and separate recent shortcuts"
    )
  }
}
