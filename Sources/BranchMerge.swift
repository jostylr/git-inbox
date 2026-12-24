import Foundation

struct Change: Equatable, Identifiable {
  let id, subject: String
  var short: String { String(id.prefix(10)) }
}
struct BranchPlan: Equatable, Identifiable {
  let spec: BranchSpec
  let checkout, tree: String
  let commits: [Change]
  let diff: String
  let canRemove: Bool
  var id: String { spec.repo }
  var fastForward: Bool
  var preview: BundlePreview? = nil
}
struct Pin: Equatable {
  let path: String
  let index: Int
  let previous: String
}
struct MergePlan: Equatable {
  let item: ThreadItem
  let branches: [BranchPlan]
  let history: String
  let pins: [Pin]
  var matching: MatchingEdits? = nil
  var primary: BranchPlan { branches.last! }
  var count: Int { branches.reduce(0) { $0 + $1.commits.count } }
}
struct LocalMerge {
  let root: URL
  init(root: URL = Repository.root) { self.root = root }
  func repo(_ spec: BranchSpec) throws -> Repository {
    let loc = try RepoLocation.resolve(spec.repo, from: root)
    return try Repository(spec.probe(named: loc.name), root: loc.root)
  }
  func displayName(_ name: String) -> String {
    guard let loc = try? RepoLocation.resolve(name, from: root) else { return "Unavailable folder" }
    if loc.name == "." { return loc.root.lastPathComponent }
    return loc.root.path == root.path ? loc.name : loc.root.lastPathComponent + "/" + loc.name
  }

  func snapshot(_ item: ThreadItem) throws {
    guard try ThreadItem.read(item.url) == item, try item.finished() == nil,
      item.message.kind != .notify
    else { throw Issue("Request changed or closed.") }
  }
  func refs(_ r: Repository, _ s: BranchSpec) throws -> String {
    try r.checkLayout()
    if s.bundle == nil {
      guard try r.line(["rev-parse", "--verify", s.sourceRef + "^{commit}"]) == s.head,
        try r.git(["symbolic-ref", "-q", s.sourceRef], accepting: [0, 1]).isEmpty
      else { throw Issue("Branch tips changed. Submit a fresh review.") }
    }
    if s.bundle == nil || s.branch != "HEAD" {
      guard try r.line(["check-ref-format", "--branch", s.branch]) == s.branch else {
        throw Issue("Invalid branch name.")
      }
    }
    guard
      try r.line(["rev-parse", "--verify", "refs/heads/main^{commit}"]) == s.base,
      try r.git(["symbolic-ref", "-q", "refs/heads/main"], accepting: [0, 1]).isEmpty
    else { throw Issue("Branch tips changed. Submit a fresh review.") }
    let current = try r.line(["symbolic-ref", "HEAD"])
    if s.bundle != nil && current != "refs/heads/main" {
      throw Issue("Choose the target checkout on main for a bundle.")
    }
    guard current == "refs/heads/main" || current == s.sourceRef else {
      throw Issue("Check out main or the proposed branch first.")
    }
    if current != "refs/heads/main" {
      guard try r.line(["for-each-ref", "--format=%(worktreepath)", "refs/heads/main"]).isEmpty
      else {
        throw Issue(
          "Main is active in another worktree. Submit the main checkout as the repository.")
      }
    }
    return current
  }
  func clean(_ r: Repository) throws {
    guard try r.git(r.diff + ["--cached", "--name-only", "-z"]).isEmpty,
      try r.git([
        "diff", "--no-ext-diff", "--no-textconv", "--ignore-submodules=all", "--name-only", "-z",
      ]).isEmpty
    else { throw Issue("Commit or move tracked edits before merging. Nothing will be stashed.") }
  }
  // Simulate both transitions before moving the first ref in the group.
  // A temporary index is unnecessary here. read-tree -n never updates the index.
  func checkCheckout(_ r: Repository, _ b: BranchPlan, _ result: String) throws {
    let from = b.checkout == "refs/heads/main" ? b.spec.base : b.spec.head
    if from != b.spec.base {
      try r.git(["read-tree", "--dry-run", "-u", "-m", from, b.spec.base])
    }
    try r.git(["read-tree", "--dry-run", "-u", "-m", from, result])
  }
  func hooks(_ r: Repository) throws {
    let path = try r.line(["rev-parse", "--path-format=absolute", "--git-path", "hooks"])
    for name in [
      "pre-merge-commit", "pre-commit", "prepare-commit-msg", "commit-msg", "post-commit",
    ] {
      if FileManager.default.isExecutableFile(atPath: path + "/" + name) {
        throw Issue("This repository has a " + name + " hook. Use its normal merge workflow.")
      }
    }
    _ = try r.line(["var", "GIT_AUTHOR_IDENT"])
    _ = try r.line(["var", "GIT_COMMITTER_IDENT"])
  }
  func branch(_ s: BranchSpec, primary: Bool, item: ThreadItem, budget: inout Int) throws
    -> BranchPlan
  {
    let target = try repo(s)
    let checked = try refs(target, s)
    let preview = s.bundle == nil ? nil : try BundlePreview(item, s, target, budget: &budget)
    let r = preview?.repository ?? target
    let lines = try r.git([
      "log", "--reverse", "--topo-order", "--format=%H%x09%s", s.base + ".." + s.head,
    ])
    let changes = try lines.split(separator: "\n").map { row -> Change in
      let parts = row.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2, parts[0].count == s.head.count, parts[0].allSatisfy({ $0.isHexDigit })
      else { throw Issue("Invalid commit list.") }
      return Change(id: String(parts[0]), subject: String(parts[1]))
    }
    guard s.recordOnly || !changes.isEmpty else { throw Issue("Already merged.") }
    let ff = try r.line(["merge-base", s.base, s.head]) == s.base
    var tree = try r.line(["rev-parse", s.head + "^{tree}"])
    if !ff {
      var conflict = false
      let report = try r.git(
        ["merge-tree", "--write-tree", "--name-only", s.base, s.head], accepting: [0, 1],
        onStatus: { conflict = $0 != 0 })
      let rows = report.components(separatedBy: "\n")
      if conflict {
        throw Issue(
          "Merge conflict. Resolve on the source branch first.\n"
            + rows.dropFirst().prefix(while: { !$0.isEmpty }).prefix(16).joined(separator: "\n"))
      }
      guard let first = rows.first, first.count == s.head.count, first.allSatisfy({ $0.isHexDigit })
      else { throw Issue("Invalid merge result.") }
      tree = first
    }
    if primary || !ff { try hooks(r) }
    let patch = try r.git(r.diff + ["--stat", "--patch", s.base, tree])
    let elsewhere = try r.line(["for-each-ref", "--format=%(worktreepath)", s.sourceRef])
    let remove =
      s.bundle == nil && !s.protectedName && (elsewhere.isEmpty || elsewhere == r.path.path)
    return BranchPlan(
      spec: s, checkout: checked, tree: tree, commits: changes, diff: patch, canRemove: remove,
      fastForward: ff, preview: preview)
  }

  func commitDiff(_ b: BranchPlan, _ c: Change) throws -> String {
    guard b.commits.contains(c) else { throw Issue("Unknown commit.") }
    let r = try b.preview?.repository ?? repo(b.spec)
    return try r.git([
      "show", "--no-ext-diff", "--no-textconv", "--stat", "--patch", "--diff-merges=first-parent",
      "--format=fuller", c.id,
    ])
  }
  func entry(_ item: ThreadItem, _ list: [BranchPlan]) -> String {
    let q = item.message
    var out =
      "## " + q.title + "\n\nRequested " + q.date + " · " + q.thread + "\n\n" + q.text + "\n"
    for b in list {
      out +=
        "\n### " + displayName(b.spec.repo) + " · " + b.spec.branch
        + (b.preview == nil ? "" : " (bundle)")
        + "\n\n"
      if b.commits.isEmpty { out += "Primary repository for this request.\n" }
      for c in b.commits { out += "- `" + c.short + "` " + c.subject + "\n" }
    }
    return out
  }
  func history(_ r: Repository, tree: String) throws -> String {
    let entry = try r.line(["ls-tree", tree, "--", "HISTORY.md"])
    if entry.isEmpty { return "# History\n" }
    guard entry.hasPrefix("100644 blob ") else {
      throw Issue("HISTORY.md must be a regular non-executable file.")
    }
    let content = try r.git(["cat-file", "blob", tree + ":HISTORY.md"])
    guard !content.contains("\u{fffd}"), !content.contains("\0") else {
      throw Issue("HISTORY.md must be UTF-8 text.")
    }
    return content
  }
  func plan(_ item: ThreadItem) throws -> MergePlan {
    try snapshot(item)
    let specs = item.message.members
    var list = [BranchPlan]()
    var common = Set<String>()
    var size = 0
    var budget = BundlePreview.limit
    for s in specs {
      do {
        let b = try branch(s, primary: s == specs.last, item: item, budget: &budget)
        let r = try repo(s)
        let dir = try r.line(["rev-parse", "--path-format=absolute", "--git-common-dir"])
        guard common.insert(dir.lowercased()).inserted else {
          throw Issue("Duplicate worktrees in request.")
        }
        size += b.diff.utf8.count
        guard size <= 32 * 1024 * 1024 else {
          throw Issue("Split this review into smaller groups.")
        }
        list.append(b)
      } catch { throw Issue(displayName(s.repo) + " · " + error.localizedDescription) }
    }
    let p = list.last!
    let r = try p.preview?.repository ?? repo(p.spec)
    _ = try history(r, tree: p.tree)
    let prefix = p.spec.repo == "." ? "" : p.spec.repo + "/"
    var pins = [Pin]()
    for (i, b) in list.dropLast().enumerated()
    where !b.spec.repo.hasPrefix("//") && b.spec.repo.hasPrefix(prefix) {
      let path = String(b.spec.repo.dropFirst(prefix.count))
      let row = try r.line(["ls-tree", p.tree, "--", path])
      if row.isEmpty {
        guard try r.line(["ls-tree", p.spec.base, "--", path]).isEmpty else {
          throw Issue("Primary branch removes " + path)
        }
        continue
      }
      guard row.hasPrefix("160000 commit "),
        let previous = row.split(separator: "\t").first?.split(separator: " ").last
      else { throw Issue("Expected direct submodule at " + path) }
      let child = try b.preview?.repository ?? repo(b.spec)
      let sha = String(previous)
      let old = try r.line(["ls-tree", p.spec.base, "--", path])
      var revisions = Set([sha])
      if old.hasPrefix("160000 commit "),
        let original = old.split(separator: "\t").first?.split(separator: " ").last
      {
        revisions.insert(String(original))
      }
      for revision in revisions {
        let reachable = try child.line([
          "rev-list", "-1", revision, "--not", b.spec.head, b.spec.base,
        ])
        guard reachable.isEmpty else {
          throw Issue("Component update would discard a pinned revision of " + path)
        }
      }
      pins.append(Pin(path: path, index: i, previous: sha))
    }
    // A failed optional comparison must not prevent saving a bundle as a branch.
    let match = list.count == 1 ? try? r.matchingEdits(p) : nil
    return MergePlan(
      item: item, branches: list, history: entry(item, list), pins: pins, matching: match)
  }

  func recordTree(_ r: Repository, _ plan: MergePlan, _ heads: [String]) throws -> String {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let idx = dir.appendingPathComponent("index").path
    let file = dir.appendingPathComponent("entry")
    let existing = try history(r, tree: plan.primary.tree)
    let value = existing + (existing.hasSuffix("\n") ? "\n" : "\n\n") + plan.history
    try Data(value.utf8).write(to: file)
    let hash = try r.line(["hash-object", "-w", "--no-filters", file.path])
    try r.git(["read-tree", plan.primary.tree], index: idx)
    try r.git(["update-index", "--add", "--cacheinfo", "100644", hash, "HISTORY.md"], index: idx)
    for pin in plan.pins {
      try r.git(["update-index", "--cacheinfo", "160000", heads[pin.index], pin.path], index: idx)
    }
    return try r.line(["write-tree"], index: idx)
  }
  func prepare(_ plan: MergePlan) throws -> [String] {
    var heads = [String]()
    for b in plan.branches {
      let s = b.spec
      let r = try repo(s)
      let primary = b.id == plan.primary.id
      if b.fastForward && !primary {
        heads.append(s.head)
        continue
      }
      let tree = primary ? try recordTree(r, plan, heads) : b.tree
      let parents = ["-p", s.base] + (s.recordOnly ? [] : ["-p", s.head])
      let sign = try r.git(["config", "--bool", "--get", "commit.gpgsign"], accepting: [0, 1])
        .hasPrefix("true")
      heads.append(
        try r.line(
          ["commit-tree", tree] + parents + ["-m", "Merge review · " + plan.item.message.title]
            + (sign ? ["-S"] : [])))
    }
    return heads
  }

  func remove(_ b: BranchPlan, _ expected: String) throws {
    let r = try repo(b.spec)
    guard b.canRemove, try r.line(["symbolic-ref", "HEAD"]) == "refs/heads/main",
      try r.line(["rev-parse", "HEAD"]) == expected,
      try r.line(["for-each-ref", "--format=%(worktreepath)", b.spec.sourceRef]).isEmpty,
      try r.line(["merge-base", b.spec.head, expected]) == b.spec.head
    else { throw Issue("Branch is protected, active or unmerged.") }
    try r.git(["update-ref", "--no-deref", "-d", b.spec.sourceRef, b.spec.head])
  }
  func saveBranch(_ reviewed: MergePlan) throws -> String {
    let fresh = try plan(reviewed.item)
    guard fresh == reviewed, fresh.branches.count == 1, let bundle = fresh.primary.preview else {
      throw Issue("Reopen a single bundle review.")
    }
    let s = fresh.primary.spec
    let r = try repo(s)
    try bundle.install(into: r)
    try snapshot(fresh.item)
    guard try refs(r, s) == fresh.primary.checkout else { throw Issue("Checkout changed.") }
    try r.git(["branch", "--no-track", s.importName, s.head])
    guard try r.line(["rev-parse", "--verify", "refs/heads/" + s.importName]) == s.head else {
      throw Issue("Inspect the imported branch before retrying.")
    }
    return "Saved local branch " + s.importName + " in " + displayName(s.repo)
      + ". Main and checkout unchanged."
  }

  func apply(
    _ reviewed: MergePlan, deleteBranches: Bool, reconcile: Bool = false,
    progress: (String) -> Void = { _ in }
  )
    throws -> String
  {
    let fresh = try plan(reviewed.item)
    guard fresh == reviewed else { throw Issue("Review changed. Reopen the request.") }
    if reconcile {
      guard fresh.branches.count == 1, let match = fresh.matching else {
        throw Issue("No exact match for the local edits. Reopen the review.")
      }
      let b = fresh.primary
      let r = try repo(b.spec)
      try snapshot(fresh.item)
      try b.preview?.install(into: r)
      progress("Preparing a backup of " + match.short + "…")
      let result = try prepare(fresh)[0]
      let backup = try r.installMatching(b, match, result: result) {
        try snapshot(fresh.item)
        guard try refs(r, b.spec) == b.checkout else { throw Issue("The checkout changed.") }
      }
      var message =
        "Merged into main · " + displayName(b.id) + " " + result.prefix(10) + "\nReconciled "
        + match.short
        + " · Backup: " + backup
      if deleteBranches && b.canRemove {
        do {
          try remove(b, result)
          message += "\nDeleted local branch · " + b.spec.branch
        } catch { message += "\nKept local branch · " + b.spec.branch }
      }
      return message
    }
    for b in fresh.branches {
      do { try clean(repo(b.spec)) } catch {
        throw Issue(displayName(b.id) + " · " + error.localizedDescription)
      }
    }
    for b in fresh.branches {
      guard let preview = b.preview else { continue }
      try snapshot(fresh.item)
      let r = try repo(b.spec)
      try preview.install(into: r)
      if !b.fastForward {
        let tree = try r.line(["merge-tree", "--write-tree", b.spec.base, b.spec.head])
        guard tree == b.tree else { throw Issue("The imported merge tree changed. Review again.") }
      }
    }
    let heads = try prepare(fresh)
    for (i, b) in fresh.branches.enumerated() {
      do { try checkCheckout(repo(b.spec), b, heads[i]) } catch {
        throw Issue(displayName(b.id) + " · " + error.localizedDescription)
      }
    }
    var done = [String]()
    for (i, b) in fresh.branches.enumerated() {
      let s = b.spec
      progress("Merging " + displayName(b.id))
      do {
        try snapshot(fresh.item)
        let r = try repo(s)
        guard try refs(r, s) == b.checkout else { throw Issue("Checkout changed.") }
        try clean(r)
        if b.checkout != "refs/heads/main" {
          try r.git([
            "switch", "--no-recurse-submodules", "--no-overwrite-ignore", "--no-guess", "main",
          ])
        }
        guard try refs(r, s) == "refs/heads/main" else { throw Issue("Main changed.") }
        try clean(r)
        try r.git([
          "-c", "submodule.recurse=false", "merge", "--ff-only", "--no-overwrite-ignore",
          "--no-autostash", "--no-edit", heads[i],
        ])
        guard try r.line(["rev-parse", "HEAD"]) == heads[i] else {
          throw Issue("Unexpected merge result.")
        }
        done.append(displayName(b.id) + " " + heads[i].prefix(10))
      } catch {
        throw Issue(
          displayName(b.id) + " · " + error.localizedDescription + "\nCompleted merges: "
            + (done.isEmpty ? "none" : done.joined(separator: ", "))
            + ". No branches removed. Check the checkout before retrying.")
      }
    }
    var removed = [String]()
    var kept = [String]()
    if deleteBranches {
      for (i, b) in fresh.branches.enumerated() where !b.spec.recordOnly && b.preview == nil {
        do {
          try remove(b, heads[i])
          removed.append(displayName(b.spec.repo) + "/" + b.spec.branch)
        } catch { kept.append(displayName(b.spec.repo) + "/" + b.spec.branch) }
      }
    }
    var result = "Merged into main · " + done.joined(separator: ", ")
    if !removed.isEmpty {
      result += "\nDeleted local branches · " + removed.joined(separator: ", ")
    }
    if !kept.isEmpty { result += "\nKept local branches · " + kept.joined(separator: ", ") }
    return result
  }
}
