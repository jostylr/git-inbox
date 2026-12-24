import Foundation

@main struct ReviewRunner {
  static func main() {
    do {
      let args = CommandLine.arguments
      let root = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath()
      guard root.lastPathComponent.hasPrefix("reviews-"),
        root.deletingLastPathComponent().lastPathComponent == ".build"
      else { throw Issue("Fixture only") }
      let item = try ThreadItem.read(URL(fileURLWithPath: args[2]))
      if args[3] == "ack" {
        try item.respond("Acknowledged")
        return
      }
      let service = LocalMerge(root: root)
      let plan = try service.plan(item)
      if let match = plan.matching { print("EXACT MATCH", match.commit, match.fileCount) }
      print(plan.history)
      for b in plan.branches {
        print("REVIEW", b.spec.repo, b.diff)
        for c in b.commits { print("COMMIT", try service.commitDiff(b, c)) }
      }
      if args[3] == "preview" { return }
      if args[3] == "stale" { try Data([32]).appendTo(item.url) }
      if args[3] == "edit-after-preview" {
        let path = root.appendingPathComponent(plan.primary.id).appendingPathComponent("base")
        try Data("new local edit".utf8).write(to: path)
      }
      let result =
        try args[3] == "save"
        ? service.saveBranch(plan)
        : service.apply(
          plan, deleteBranches: args[3] == "delete",
          reconcile: ["reconcile", "edit-after-preview"].contains(args[3]))
      print(result)
      try item.respond(result)
    } catch {
      print(error.localizedDescription)
      exit(1)
    }
  }
}
extension Data {
  func appendTo(_ url: URL) throws {
    let h = try FileHandle(forWritingTo: url)
    defer { try? h.close() }
    try h.seekToEnd()
    try h.write(contentsOf: self)
  }
}
