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
      while box.busy { try await Task.sleep(nanoseconds: 50_000_000) }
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
  }
}
