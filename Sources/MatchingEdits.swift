import Darwin
import Foundation

// Offer the special approval only for an exact, complete snapshot of a single
// incoming commit. Never combine matching paths from different revisions.
struct MatchingEdits: Equatable {
  let commit: String
  let fileCount: Int
  let remaining: String
  var short: String { String(commit.prefix(10)) }
}

extension Repository {
  private typealias Entries = [String: String]

  private func entries(_ revision: String) throws -> Entries {
    let raw = try git(["ls-tree", "-r", "-z", revision])
    var result = Entries()
    for row in raw.split(separator: "\0") {
      let parts = row.split(separator: "\t", maxSplits: 1)
      guard parts.count == 2,
        parts[0].hasPrefix("100644 blob ") || parts[0].hasPrefix("100755 blob ")
      else {
        throw Issue("Matching edits require regular files without symlinks or submodules.")
      }
      let name = String(parts[1])
      guard result.updateValue(String(parts[0]), forKey: name) == nil else {
        throw Issue("Ambiguous filename.")
      }
    }
    return result
  }

  // Hash bytes without Git clean filters or index stat shortcuts. Include every
  // incoming path, even if it is ignored locally (renamed PDFs, for example).
  private func diskEntries(_ paths: Set<String>) throws -> Entries {
    var files = [String]()
    var modes = [String]()
    var folded = Set<String>()
    for name in paths.sorted() {
      let components = name.components(separatedBy: "/")
      guard !name.contains("\u{fffd}"), !name.utf8.contains(where: { $0 < 32 }),
        folded.insert(name.lowercased()).inserted,
        components.allSatisfy({ !["", ".", "..", ".git"].contains($0.lowercased()) })
      else { throw Issue("Unsupported or ambiguous checkout paths.") }
      var dest = path
      for part in components.dropLast() {
        dest.appendPathComponent(part)
        var info = stat()
        if lstat(dest.path, &info) == 0 {
          guard info.st_mode & S_IFMT == S_IFDIR else { throw Issue("Unsafe directory: " + name) }
        } else if errno != ENOENT {
          throw Issue("Cannot inspect " + name)
        }
      }
      dest.appendPathComponent(components.last!)
      var info = stat()
      if lstat(dest.path, &info) != 0 {
        guard errno == ENOENT else { throw Issue("Cannot inspect " + name) }
        continue
      }
      guard info.st_mode & S_IFMT == S_IFREG else {
        throw Issue("Expected a regular file: " + name)
      }
      files.append(name)
      modes.append(info.st_mode & S_IXUSR != 0 ? "100755 blob " : "100644 blob ")
    }
    var result = Entries()
    for start in stride(from: 0, to: files.count, by: 64) {
      let chunk = files[start..<min(start + 64, files.count)]
      let hashes = try git(["hash-object", "--no-filters", "--"] + chunk).split(separator: "\n")
      guard hashes.count == chunk.count else { throw Issue("Incomplete file comparison.") }
      for (i, hash) in zip(chunk.indices, hashes) { result[files[i]] = modes[i] + hash }
    }
    return result
  }

  private func pathsToCompare(_ spec: BranchSpec) throws -> Set<String> {
    guard
      try git(diff + ["--cached", "--ita-visible-in-index", "--name-only", "-z", spec.base])
        .isEmpty,
      try line(["rev-parse", "--shared-index-path"]).isEmpty,
      try git(["ls-files", "-v", "-z"]).split(separator: "\0").allSatisfy({ $0.hasPrefix("H ") })
    else { throw Issue("Resolve staged edits, sparse or hidden index entries first.") }
    let names = try git(["ls-files", "--cached", "--others", "--exclude-standard", "-z"])
    return Set(names.split(separator: "\0").map(String.init)).union(["HISTORY.md"])
  }

  func matchingEdits(_ b: BranchPlan) throws -> MatchingEdits? {
    guard b.fastForward, b.checkout == "refs/heads/main", !b.spec.recordOnly else { return nil }
    let s = b.spec
    let changed = try git(diff + ["--name-only", "-z"])
    // Also handle a change consisting only of new files already on disk.
    if changed.isEmpty {
      let adds = try git(diff + ["--name-only", "--diff-filter=A", "-z", s.base, s.head])
      guard
        adds.split(separator: "\0").contains(where: {
          FileManager.default.fileExists(atPath: path.appendingPathComponent(String($0)).path)
        })
      else { return nil }
    }
    let candidates = try git([
      "rev-list", "--first-parent", "--max-count=64", s.base + ".." + s.head,
    ])
    var paths = try pathsToCompare(s).union(entries(s.head).keys)
    var snapshots = [(String, Entries)]()
    var total = 0
    for candidate in candidates.split(separator: "\n").map(String.init) {
      let tree = try entries(candidate)
      total += tree.count
      guard total <= 250_000 else { throw Issue("Too many files to compare automatically.") }
      paths.formUnion(tree.keys)
      snapshots.append((candidate, tree))
    }
    let disk = try diskEntries(paths)
    guard let (commit, _) = snapshots.first(where: { $0.1 == disk }),
      try line(["merge-base", s.base, commit]) == s.base
    else { return nil }
    let patch = try git(diff + ["--stat", "--patch", commit, s.head])
    return MatchingEdits(commit: commit, fileCount: disk.count, remaining: patch)
  }

  // Use Git's two-tree checkout against a disposable index built from the
  // verified snapshot. This writes only the remaining delta and HISTORY.md.
  func installMatching(
    _ b: BranchPlan, _ match: MatchingEdits, result: String,
    validate: () throws -> Void
  ) throws -> String {
    let s = b.spec
    let dir = try stagingArea()
    var keep = false
    defer { if !keep { try? FileManager.default.removeItem(at: dir) } }
    let metadata = try metadataDirectory()
    let real = metadata.appendingPathComponent("index")
    let lock = metadata.appendingPathComponent("index.lock")
    guard real.resolvingSymlinksInPath().path == real.path else {
      throw Issue("Unexpected index path.")
    }
    let original = try Data(contentsOf: real)
    let work = dir.appendingPathComponent("work.index").path
    let next = dir.appendingPathComponent("result.index")
    try git(["read-tree", match.commit], index: work)
    try git(["update-index", "--refresh"], index: work)
    try checkout(match.commit, result, index: work, dry: true)
    try git(["read-tree", result], index: next.path)
    try original.write(to: dir.appendingPathComponent("original.index"))
    let backup = "refs/git-inbox/backups/" + dir.lastPathComponent
    let notes = """
      Original main \(s.base)
      Local files \(match.commit)
      Backup ref \(backup)
      Approved result \(result)
      The original index is saved here. To inspect the matching files separately,
      use git worktree add --detach NEW_DIRECTORY \(backup) from the repository.
      Unrelated ignored files remain in the original checkout.
      """
    try notes.write(to: dir.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
    try git(
      diff + [
        "--binary", "--full-index", "--output=" + dir.appendingPathComponent("matching.patch").path,
        s.base, match.commit,
      ])
    try validate()
    try Data(contentsOf: next).write(to: lock, options: .withoutOverwriting)
    var ownsLock = true
    defer { if ownsLock { try? FileManager.default.removeItem(at: lock) } }
    func stillOriginal() throws {
      guard try Data(contentsOf: real) == original,
        try line(["symbolic-ref", "HEAD"]) == "refs/heads/main",
        try line(["rev-parse", "HEAD"]) == s.base,
        try git(["symbolic-ref", "-q", "refs/heads/main"], accepting: [0, 1]).isEmpty
      else {
        throw Issue("Checkout changed during approval.")
      }
      if s.bundle == nil {
        guard try line(["rev-parse", s.sourceRef]) == s.head else {
          throw Issue("Source branch changed.")
        }
      }
    }
    try stillOriginal()
    try git([
      "update-ref", "--no-deref", backup, match.commit, String(repeating: "0", count: s.base.count),
    ])
    keep = true
    let update = [
      "update-ref", "--no-deref", "-m", "Git Inbox: merge matching edits", "refs/heads/main",
    ]
    var advanced = false
    var installed = false
    do {
      let before = try entries(match.commit)
      let after = try entries(result)
      let paths = try pathsToCompare(s).union(before.keys).union(after.keys)
      guard try diskEntries(paths) == before else {
        throw Issue("Files changed after review. Reopen the request.")
      }
      try stillOriginal()
      try checkout(match.commit, result, index: work, dry: false)
      installed = true
      guard try diskEntries(paths.union(pathsToCompare(s))) == after else {
        throw Issue("Unexpected files after checkout.")
      }
      try stillOriginal()
      try git(update + [result, s.base])
      advanced = true
      guard rename(lock.path, real.path) == 0 else {
        throw Issue("Could not install the reviewed index.")
      }
      ownsLock = false
    } catch {
      var warning = ""
      do {
        if advanced { try git(update + [s.base, result]) }
        if installed { try checkout(result, match.commit, index: work, dry: false) }
      } catch { warning = " Rollback incomplete. Inspect the checkout." }
      throw Issue(error.localizedDescription + warning + " Recovery: " + dir.path)
    }
    return dir.path
  }
}
