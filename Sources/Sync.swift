import Foundation

extension Ticket {
  func checkPending() throws {
    guard url.resolvingSymlinksInPath().path == url.path, try Self.read(url) == self,
      !FileManager.default.fileExists(atPath: url.appendingPathExtension("result").path)
    else { throw Issue("Request changed or closed. Review again.") }
  }
}

struct SyncOutcome {
  let status: String
  var next: Proposal?
  var problem: String?
  var synced = false
}

extension Repository {
  static func syncProposal(_ name: String, requireMain: Bool, root: URL = Repository.root) throws
    -> Proposal
  {
    let probe = try Repository(
      Proposal(
        repo: name, branch: "main",
        head: String(repeating: "0", count: 40), message: "", action: .sync, files: []), root: root)
    try probe.checkLayout()
    try probe.requireOrigin()
    let ref = try probe.line(["symbolic-ref", "HEAD"])
    guard ref.hasPrefix("refs/heads/"), !requireMain || ref == "refs/heads/main" else {
      throw Issue("Check out main before syncing this merge.")
    }
    let head = try probe.line(["rev-parse", "--verify", "HEAD^{commit}"])
    return Proposal(
      repo: name, branch: String(ref.dropFirst(11)), head: head, message: "",
      action: .sync, files: [])
  }

  // Only a foreground button invokes this. No ticket field enables automatic publication.
  func sync(ticket: Ticket, reviewed: Review?, progress: (String) -> Void) throws -> SyncOutcome {
    guard ticket.proposal == q, [.sync, .pull, .fetch].contains(q.action) else {
      throw Issue("Expected a sync, pull or fetch request.")
    }
    let initial = try reviewed ?? review()
    progress("Fetching origin/" + q.branch + "…")
    try ticket.checkPending()
    var status = try approve(initial)
    if q.action == .fetch { return SyncOutcome(status: status) }
    do {
      guard let step = try next(after: initial, result: status) else {
        let same = try cachedAfterFetch() == q.head
        return SyncOutcome(
          status: status + (same ? " · Up to date" : " · Local commits kept. No pull or push."),
          synced: same)
      }
      let repo = try Repository(step, root: boundary)
      guard let base = step.expectedBase,
        try repo.line(["ls-remote", "--refs", "--exit-code", initial.target, remoteRef]) == base
          + "\t" + remoteRef
      else { throw Issue("Origin moved during sync. Fetch again.") }
      func pause(_ reason: String) -> SyncOutcome {
        SyncOutcome(status: status + " · " + reason, next: q.action == .pull ? nil : step)
      }
      if try !repo.checkoutStatus().isEmpty {
        return pause("Local changes kept. Automatic sync paused.")
      }
      if step.action == .merge {
        let plan = try repo.review()
        guard plan.plan == .fastForward else {
          return pause("Both sides changed. Review the merge.")
        }
        try ticket.checkPending()
        progress(status + "\nFast-forwarding " + q.branch + "…")
        status += " · " + (try repo.approve(plan))
        guard try line(["rev-parse", "HEAD"]) == base else {
          throw Issue("Check the updated branch.")
        }
        return SyncOutcome(status: status, synced: true)
      }
      guard q.action == .sync, step.action == .dryRun else { throw Issue("Unexpected sync step.") }
      let pointers = try git(diff + ["--raw", base, q.head, "--"])
      if pointers.split(separator: "\n").contains(where: {
        $0.hasPrefix(":160000 ") || $0.dropFirst(8).hasPrefix("160000 ")
      }) {
        return pause("Check submodule publication before pushing the parent.")
      }
      try ticket.checkPending()
      progress(status + "\nTesting push…")
      let test = try repo.review()
      let verdict = try repo.approve(test)
      guard let live = try repo.next(after: test, result: verdict), live.action == .push,
        live.expectedBase == base, live.expectedTarget == initial.target, live.head == q.head
      else { throw Issue(verdict + " Stopped before publishing.") }
      status += " · Dry run passed"
      let publisher = try Repository(live, root: boundary)
      let final = try publisher.review()
      guard final == test, try publisher.checkoutStatus().isEmpty else {
        throw Issue("The checkout or push changed after the dry run. Start a new sync.")
      }
      progress(status + "\nPushing and verifying…")
      try ticket.checkPending()
      status += " · " + (try publisher.approve(final))
      return SyncOutcome(status: status, synced: true)
    } catch {
      return SyncOutcome(
        status: status + " · Sync interrupted. Check Git before retrying.",
        problem: error.localizedDescription)
    }
  }
}
