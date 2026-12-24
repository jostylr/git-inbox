import Foundation

// Integration harness. Only operate in a newly created disposable test area.
@main struct Runner {
  static func main() {
    do {
      let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
      guard root.lastPathComponent.hasPrefix("inbox-test-"),
        root.deletingLastPathComponent().lastPathComponent == ".build"
      else { throw Issue("Test boundary") }
      let ticket = try Ticket.read(URL(fileURLWithPath: CommandLine.arguments[2]))
      let repo = try Repository(ticket.proposal, root: root)
      if CommandLine.arguments[3] == "dry-local" {
        let local = root.appendingPathComponent("remote.git").path
        guard ticket.proposal.action == .dryRun,
          try repo.git(["remote", "get-url", "--all", "origin"]) == local + "\n",
          try repo.git(["remote", "get-url", "--push", "--all", "origin"]) == local + "\n"
        else { throw Issue("Only a temporary local remote is allowed.") }
        let review = Review(tree: CommandLine.arguments[4], target: local, summary: "", detail: "")
        print(try repo.testPush(review))
        return
      }
      let preview = try repo.review()
      print(preview.target, preview.summary, preview.detail)
      let action = CommandLine.arguments[3]
      if action == "publish-fixture" {
        let local = root.appendingPathComponent("remote.git").path
        guard ticket.proposal.action == .publishMerge, preview.target == local,
          try repo.git(["remote", "get-url", "--all", "origin"]) == local + "\n",
          try repo.git(["remote", "get-url", "--push", "--all", "origin"]) == local + "\n"
        else { throw Issue("Refusing to push outside the bare test fixture.") }
        print(try repo.approve(preview))
        return
      }
      if action == "workflow" || action == "stale" {
        let local = root.appendingPathComponent("remote.git").path
        guard preview.target == local, ticket.proposal.action != .push,
          ticket.proposal.action != .publishMerge
        else { throw Issue("Only local tests allowed.") }
        if action == "stale" { try repo.git(["update-ref", "refs/remotes/origin/main", "HEAD"]) }
        let result = try repo.approve(preview)
        print(result)
        if let next = try repo.next(after: preview, result: result) {
          try JSONEncoder().encode(next).write(to: root.appendingPathComponent("next.json"))
        }
        return
      }
      if action != "review" {
        guard ticket.proposal.action == .commit else {
          throw Issue("Push is never executed by tests.")
        }
        if action == "race" {
          try "edited after approval".write(
            to: repo.path.appendingPathComponent("one file"), atomically: true, encoding: .utf8)
        }
        print(try repo.approve(preview))
      }
    } catch {
      print(error.localizedDescription)
      exit(1)
    }
  }
}
