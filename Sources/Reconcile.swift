import CryptoKit
import Darwin
import Foundation

// Four trees keep partial staging distinct. Submodule working directories are never staged.
struct Carry: Codable, Equatable {
  let oldIndex, oldWork, newIndex, newWork, statusHash: String
  static func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

extension Repository {
  private var manager: FileManager { .default }

  private func metadataDirectory() throws -> URL {
    let dir = URL(fileURLWithPath: try line(["rev-parse", "--absolute-git-dir"]))
      .resolvingSymlinksInPath()
    guard dir.path.hasPrefix(boundary.path + "/") else {
      throw Issue("Git directory is outside the workspace.")
    }
    return dir
  }

  private func transfer(_ from: String, _ local: String, onto newer: String, layer: String) throws
    -> String
  {
    if from == local { return newer }
    if from == newer || local == newer { return local }
    var conflict = false
    let output = try git(
      ["merge-tree", "--write-tree", "--name-only", "--merge-base=" + from, newer, local],
      accepting: [0, 1], onStatus: { conflict = $0 != 0 })
    let lines = output.components(separatedBy: "\n")
    if conflict {
      let paths = lines.dropFirst().prefix(while: { !$0.isEmpty }).prefix(20).joined(
        separator: "\n")
      throw Issue(
        "Conflicting " + layer
          + " edits. The checkout is unchanged. Resolve these paths before retrying.\n" + paths)
    }
    guard let value = lines.first, value.count == q.head.count, value.allSatisfy({ $0.isHexDigit })
    else { throw Issue("Git returned no combined tree.") }
    return value
  }

  private func checkout(_ from: String, _ to: String, index: String, dry: Bool) throws {
    try git(
      ["-c", "submodule.recurse=false", "read-tree", "--no-recurse-submodules", "-m", "-u"]
        + (dry ? ["--dry-run"] : []) + [from, to], index: index)
  }

  // Use a private copy of the index. No stash, HEAD update, checkout or real staging on preview.
  private func prepare(_ base: String, dir: URL, status: String) throws -> Carry {
    let gitDir = try metadataDirectory()
    let idx = gitDir.appendingPathComponent("index")
    let temp = dir.appendingPathComponent("work.index")
    guard idx.resolvingSymlinksInPath().path == idx.path,
      try line(["rev-parse", "--shared-index-path"]).isEmpty,
      try git(["ls-files", "-v", "-z"]).split(separator: "\0").allSatisfy({ $0.hasPrefix("H ") })
    else {
      throw Issue(
        "Resolve conflicts or disable sparse, split and hidden index entries before updating.")
    }
    let original = try Data(contentsOf: idx)
    try original.write(to: dir.appendingPathComponent("original.index"))
    try original.write(to: temp)
    let index = temp.path
    let old = try line(["rev-parse", q.head + "^{tree}"])
    let incoming = try line(["rev-parse", base + "^{tree}"])
    let staged = try line(["write-tree"], index: index)
    // Intent-to-add entries are not representable by write-tree.
    guard
      try git(diff + ["--cached", "--ita-invisible-in-index", "--name-only", "-z"], index: index)
        == git(diff + ["--cached", "--ita-visible-in-index", "--name-only", "-z"], index: index)
    else {
      throw Issue("Finish staging intent-to-add files before updating.")
    }
    let dirty = try git(diff + ["--ignore-submodules=all", "--name-only", "-z"], index: index)
      .split(separator: "\0").map(String.init)
    guard dirty.joined().utf8.count < 120000, !dirty.contains(where: { $0.contains("\u{FFFD}") })
    else { throw Issue("Unsupported changed path list.") }
    if !dirty.isEmpty { try git(["add", "--update", "--"] + dirty, index: index) }
    let work = try line(["write-tree"], index: index)
    let stagedNew = try transfer(old, staged, onto: incoming, layer: "staged")
    let workNew = try transfer(staged, work, onto: stagedNew, layer: "unstaged")
    // Do not move or remove a nested checkout even if upstream did so.
    let raw = try git(diff + ["--raw", "--no-abbrev", work, workNew])
    guard
      !raw.split(separator: "\n").contains(where: {
        $0.hasPrefix(":160000 ") && !$0.hasPrefix(":160000 160000 ")
      })
    else {
      throw Issue("An incoming change removes or replaces a submodule. Inspect it separately.")
    }
    // Explicitly check new paths, including ignored files and dangling links.
    let adds = try git(diff + ["--diff-filter=A", "--name-only", "-z", work, workNew]).split(
      separator: "\0")
    for rel in adds {
      let dest = path.appendingPathComponent(String(rel))
      var statBuf = stat()
      if lstat(dest.path, &statBuf) == 0 || errno != ENOENT {
        throw Issue("Untracked or ignored path in the way: " + rel + ". No files changed.")
      }
    }
    try checkout(work, workNew, index: index, dry: true)
    try git(["read-tree", stagedNew], index: dir.appendingPathComponent("combined.index").path)
    return Carry(
      oldIndex: staged, oldWork: work, newIndex: stagedNew, newWork: workNew,
      statusHash: Carry.hash(Data(status.utf8)))
  }

  private func stagingArea() throws -> URL {
    let dir = try metadataDirectory().appendingPathComponent("inbox-" + UUID().uuidString)
    try manager.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return dir
  }

  func reconcileReview(_ base: String, target: String, status: String) throws -> Review {
    let dir = try stagingArea()
    defer { try? manager.removeItem(at: dir) }
    let plan = try prepare(base, dir: dir, status: status)
    let log = try git(["log", "--format=%h  %s", q.head + ".." + base])
    let changes = try git(diff + ["--stat", "--patch", plan.oldWork, plan.newWork])
    let staged = try git(diff + ["--stat", base, plan.newIndex])
    let unstaged = try git(diff + ["--stat", plan.newIndex, plan.newWork])
    let summary = """
      Fast-forward \(q.branch) to \(base.prefix(10))
      Keep untracked files and submodule checkouts in place.
      Identical edits are absorbed. Save a recovery copy inside Git metadata.

      Staged after update
      \(staged.isEmpty ? "None" : staged)
      Unstaged after update (parent files)
      \(unstaged.isEmpty ? "None" : unstaged)

      Incoming commits
      \(log)
      Changes to the current files and submodule pins
      """
    return Review(
      tree: plan.newWork, target: target, summary: summary, detail: changes,
      plan: .reconcile, incoming: base, carry: plan)
  }

  func applyReconciliation(_ seen: Review) throws -> String {
    let dir = try stagingArea()
    var keep = false
    defer { if !keep { try? manager.removeItem(at: dir) } }
    let status = try git([
      "status", "--porcelain=v1", "--untracked-files=normal", "--ignore-submodules=none",
    ])
    let base = seen.incoming
    let plan = try prepare(base, dir: dir, status: status)
    guard plan == seen.carry, try line(["merge-base", q.head, base]) == q.head else {
      throw Issue("The local or incoming files changed. Review again.")
    }
    let metadata = try metadataDirectory()
    let idx = metadata.appendingPathComponent("index")
    let lock = metadata.appendingPathComponent("index.lock")
    let workIndex = dir.appendingPathComponent("work.index").path
    for (label, old, new) in [
      ("staged", q.head, plan.oldIndex), ("unstaged", plan.oldIndex, plan.oldWork),
    ] {
      try git(
        diff + [
          "--binary", "--full-index",
          "--output=" + dir.appendingPathComponent(label + ".patch").path, old, new,
        ])
    }
    try JSONEncoder().encode(plan).write(to: dir.appendingPathComponent("trees.json"))
    let notes =
      "Original HEAD " + q.head + "\nDestination " + base + "\nBranch " + q.branch
      + "\nRestore into a separate clean checkout of the original HEAD. Apply staged.patch with git apply --index, then unstaged.patch with git apply. Skip empty patches. Untracked files and nested repositories were left in place.\n"
    try notes.write(to: dir.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
    try checkHead()
    let nextIndex = try Data(contentsOf: dir.appendingPathComponent("combined.index"))
    try nextIndex.write(to: lock, options: .withoutOverwriting)
    var ownsLock = true
    defer { if ownsLock { try? manager.removeItem(at: lock) } }
    guard
      try Data(contentsOf: idx) == Data(contentsOf: dir.appendingPathComponent("original.index")),
      try cached() == base, try line(["symbolic-ref", "HEAD"]) == remoteRef,
      try line(["rev-parse", "HEAD"]) == q.head
    else { throw Issue("Checkout changed. Review again.") }
    let update = ["update-ref", "-m", "Git Inbox: fast-forward with local edits", remoteRef]
    var installed = false
    var advanced = false
    keep = true
    do {
      try checkout(plan.oldWork, plan.newWork, index: workIndex, dry: false)
      installed = true
      guard
        try git(diff + ["--ignore-submodules=all", "--name-only", "-z"], index: workIndex).isEmpty
      else { throw Issue("Working files changed during checkout.") }
      try git(update + [base, q.head])
      advanced = true
      guard rename(lock.path, idx.path) == 0 else {
        throw Issue("Could not install the combined index.")
      }
      ownsLock = false
    } catch {
      var warning = ""
      do {
        if advanced { try git(update + [q.head, base]) }
        if installed { try checkout(plan.newWork, plan.oldWork, index: workIndex, dry: false) }
      } catch { warning = " Automatic rollback was incomplete. Inspect the checkout." }
      throw Issue(error.localizedDescription + warning + " Recovery files: " + dir.path)
    }
    return "Updated " + q.branch + " to " + base.prefix(10) + ". Local edits retained. Recovery: "
      + dir.lastPathComponent
  }
}
