import CryptoKit
import Foundation

struct Issue: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}
enum Action: String, Codable {
  case commit, push, fetch, merge, sync, pull
  case testMerge = "merged-dry-run"
  case publishMerge = "merged-push"
  var isTest: Bool { self == .dryRun || self == .testMerge }
  var isolated: Bool { self == .testMerge || self == .publishMerge }
  // Separate action so older app builds reject this request instead of publishing.
  case dryRun = "push-dry-run"
}
struct Proposal: Codable, Equatable {
  let repo, branch, head, message: String
  let action: Action
  let files: [String]
  var guided: Bool?
  var expectedBase: String?
  var expectedTarget: String?
  var candidate: String?

  // Older requests omit the workflow fields.
  enum CodingKeys: String, CodingKey {
    case repo, branch, head, message, action, files, guided, expectedBase, expectedTarget, candidate
  }
  func validate() throws {
    func plain(_ value: String) -> Bool {
      !value.unicodeScalars.contains {
        $0.properties.generalCategory == .format || CharacterSet.controlCharacters.contains($0)
          || CharacterSet.newlines.contains($0)
      }
    }
    func relative(_ name: String) -> Bool {
      plain(name) && name.utf8.count < 4096
        && name.components(separatedBy: "/").allSatisfy {
          !["", ".", "..", ".git"].contains($0.lowercased())
        }
    }
    guard repo == "." || relative(repo), plain(branch), !branch.isEmpty, !branch.hasPrefix("-"),
      head.isEmpty
        || head.range(of: #"^([a-f0-9]{40}|[a-f0-9]{64})$"#, options: .regularExpression) != nil,
      files.count <= 1000, Set(files).count == files.count, files.allSatisfy(relative),
      files.joined().utf8.count <= 120000, message.count <= 4000,
      message.components(separatedBy: "\n").allSatisfy(plain)
    else { throw Issue("Invalid request fields.") }
    guard action.isolated == (candidate != nil),
      [candidate, expectedBase].compactMap({ $0 }).allSatisfy({
        $0.count == head.count && !$0.isEmpty && $0.allSatisfy({ $0.isHexDigit })
      })
    else { throw Issue("Invalid workflow revision.") }
    switch action {
    case .commit:
      guard !files.isEmpty, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { throw Issue("Missing files or commit message.") }
    case .push, .dryRun, .sync, .pull, .merge, .fetch, .testMerge, .publishMerge:
      guard files.isEmpty, message.isEmpty, !head.isEmpty else {
        throw Issue("Invalid branch proposal.")
      }
    }
  }
}
struct Ticket: Identifiable, Equatable {
  let id: String
  let proposal: Proposal
  let url: URL
  static func read(_ url: URL) throws -> Ticket {
    let attr = try url.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ])
    guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
      attr.isRegularFile == true, attr.isSymbolicLink != true, (attr.fileSize ?? Int.max) <= 262144
    else { throw Issue("Unsupported request file.") }
    let data = try Data(contentsOf: url)
    let proposal = try JSONDecoder().decode(Proposal.self, from: data)
    try proposal.validate()
    return Ticket(
      id: url.lastPathComponent
        + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
      proposal: proposal, url: url)
  }
}
struct Review: Equatable {
  let tree, target, summary, detail: String
  enum Plan { case basic, fastForward, reconcile, merge, isolate, reuse }
  var plan: Plan = .basic
  var incoming: String = ""
  var carry: Carry?
}
struct Repository {
  #if BATCH_FIXTURE
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appendingPathComponent("repos")
  #else
    static var root: URL {
      URL(fileURLWithPath: Workspace.current?.root ?? Workspace.legacy, isDirectory: true)
    }
  #endif
  let path, boundary: URL
  let q: Proposal
  var isolatedObjects: (path: String, alternate: String)?
  private let fm = FileManager.default
  init(_ proposal: Proposal, root: URL = root) throws {
    try proposal.validate()
    q = proposal
    guard Workspace.available(root.path) else {
      throw Issue("Repository folder is unavailable or was redirected.")
    }
    boundary = root
    path = RepoLocation(root: root, name: q.repo).url
    guard path.resolvingSymlinksInPath().path == path.path,
      fm.fileExists(atPath: path.appendingPathComponent(".git").path)
    else { throw Issue("Missing repository or indirect path.") }
  }

  // No shell. Git runs only after the user acts on a trusted repository.
  @discardableResult
  func git(
    _ args: [String], index: String? = nil, accepting: Set<Int32> = [0],
    onStatus: ((Int32) -> Void)? = nil
  ) throws -> String {
    let activity = GitActivity.current.get()
    let readable = activity?.begin(args, repo: q.repo) == true
    let process = Process()
    let out = Pipe()
    let err = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.currentDirectoryURL = path
    process.arguments =
      [
        "--literal-pathspecs", "--no-optional-locks", "-c", "core.fsmonitor=false",
        "-c", "color.ui=false", "-c", "core.quotePath=true",
      ] + args
    var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
    env["LC_ALL"] = "C"
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_SSH_COMMAND"] =
      "/usr/bin/ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=10"
    env["GIT_INDEX_FILE"] = index
    if let isolatedObjects {
      env["GIT_OBJECT_DIRECTORY"] = isolatedObjects.path
      env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = isolatedObjects.alternate
    }
    env["GIT_NO_LAZY_FETCH"] = "1"
    env["GIT_NO_REPLACE_OBJECTS"] = "1"
    process.environment = env
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = out
    process.standardError = err
    let errors = DispatchGroup()
    let stderr = Bytes()
    errors.enter()
    DispatchQueue.global().async {
      stderr.drain(
        err.fileHandleForReading, reader: activity.map { GitActivity.Reader($0, stream: 1) })
      errors.leave()
    }
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do { try process.run() } catch {
      err.fileHandleForWriting.closeFile()
      throw error
    }
    let stdout = Bytes()
    stdout.drain(
      out.fileHandleForReading,
      reader: readable ? activity.map { GitActivity.Reader($0, stream: 0) } : nil)
    exited.wait()
    errors.wait()
    onStatus?(process.terminationStatus)
    guard accepting.contains(process.terminationStatus) else {
      throw Issue(
        String(decoding: stderr.data.prefix(4096), as: UTF8.self)
          + String(decoding: stdout.data.prefix(1024), as: UTF8.self)
          + "\nGit exited with status \(process.terminationStatus).")
    }
    guard !stdout.overflow else {
      throw Issue("Preview exceeds 4 MiB. Request a smaller set of files.")
    }
    return String(decoding: stdout.data, as: UTF8.self)
  }
  private final class Bytes: @unchecked Sendable {
    var data = Data(), overflow = false
    func drain(_ file: FileHandle, reader: GitActivity.Reader?) {
      var reader = reader
      defer { reader?.finish() }
      while true {
        // Return as soon as any bytes arrive, even for small hook writes.
        let chunk = file.availableData
        if chunk.isEmpty { break }
        reader?.feed(chunk)
        if data.count + chunk.count <= 4 * 1024 * 1024 {
          data.append(chunk)
        } else {
          overflow = true
        }
      }
    }
  }
  func line(_ args: [String], index: String? = nil) throws -> String {
    var s = try git(args, index: index)
    if s.last == "\n" { s.removeLast() }
    return s
  }
  func checkHead() throws {
    guard try line(["rev-parse", "--show-toplevel"]) == path.path,
      try line(["symbolic-ref", "HEAD"]) == "refs/heads/" + q.branch,
      try line(["for-each-ref", "--format=%(objectname)", "refs/heads/" + q.branch]) == q.head
    else { throw Issue("Branch or HEAD changed. Send a fresh request.") }
    try checkLayout()
  }
  func checkLayout() throws {
    guard try line(["rev-parse", "--show-toplevel"]) == path.path else {
      throw Issue("Invalid repository root.")
    }
    for key in ["--absolute-git-dir", "--git-common-dir"] {
      let dir = URL(fileURLWithPath: try line(["rev-parse", "--path-format=absolute", key]))
        .resolvingSymlinksInPath()
      guard dir.path.hasPrefix(boundary.path + "/") else {
        throw Issue("Unexpected Git directory.")
      }
      for item in [
        "MERGE_HEAD", "REBASE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply",
        "rebase-merge", "sequencer", "index.lock",
      ] {
        if fm.fileExists(atPath: dir.appendingPathComponent(item).path) {
          throw Issue("Finish the existing Git operation first.")
        }
      }
    }
  }
  let diff = [
    "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames",
    "--ignore-submodules=none",
  ]
  private func commitReview() throws -> Review {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }
    let idx = dir.appendingPathComponent("index").path
    try git(["read-tree", q.head.isEmpty ? "--empty" : q.head], index: idx)
    try git(["add", "-A", "--"] + q.files, index: idx)
    let tree = try line(["write-tree"], index: idx)
    let staged = try git(diff + ["--cached", "--name-only", "-z"])
    if !staged.isEmpty, try !git(diff + ["--cached", "--name-only", "-z", tree, "--"]).isEmpty {
      throw Issue(
        "The real index contains other or partial changes. Resolve those separately before committing."
      )
    }
    let changed = try git(diff + ["--cached", "--name-only", "-z"], index: idx).split(
      separator: "\0"
    ).map(String.init)
    guard Set(changed) == Set(q.files) else {
      throw Issue("File list changed or includes a directory. Send a new proposal.")
    }
    let summary = try git(diff + ["--cached", "--stat"], index: idx)
    let patch = try git(diff + ["--cached", "--patch"], index: idx)
    return Review(tree: tree, target: "", summary: summary, detail: patch)
  }
  func requireOrigin() throws {
    let remotes = try git(["remote"]).split(separator: "\n")
    guard remotes.contains("origin") else {
      throw Issue(remotes.isEmpty ? "No remote configured" : "No origin remote configured")
    }
  }
  private func origin() throws -> String {
    try requireOrigin()
    guard
      try line(["config", "--type=bool", "--default=false", "--get", "remote.origin.mirror"])
        == "false"
    else {
      throw Issue("Mirror remotes are unsupported.")
    }
    let target = try line(["remote", "get-url", "--push", "--all", "origin"])
    #if BATCH_FIXTURE
      guard boundary.lastPathComponent == "repos",
        boundary.deletingLastPathComponent().lastPathComponent.hasPrefix("batch-test-"),
        target == path.path + ".git", try line(["remote", "get-url", "--all", "origin"]) == target,
        q.expectedTarget == nil || target == q.expectedTarget
      else { throw Issue("Fixture requires an isolated local remote.") }
      return target
    #else
      #if INBOX_TEST
        if target == boundary.appendingPathComponent("remote.git").path,
          try line(["remote", "get-url", "--all", "origin"]) == target
        {
          return target
        }
      #endif
      #if INBOX_TEST
        let allowed = Workspace(root: boundary.path, owners: ["example-org"]).permits(target)
      #else
        let allowed = Workspace.current?.permits(target) == true
      #endif
      guard allowed, try line(["remote", "get-url", "--all", "origin"]) == target else {
        throw Issue(
          "Use one direct GitHub SSH destination for fetch and push. Check allowed owners in Settings."
        )
      }
      if let expected = q.expectedTarget, expected != target {
        throw Issue("Origin changed. Start a fresh sync.")
      }
      return target
    #endif
  }

  private var tracking: String { "refs/remotes/origin/" + q.branch }
  var remoteRef: String { "refs/heads/" + q.branch }
  private var source: String { q.candidate ?? q.head }
  private func revision(_ ref: String) throws -> String {
    let text = try line(["for-each-ref", "--format=%(refname) %(objectname)", ref])
    for row in text.split(separator: "\n") {
      let fields = row.split(separator: " ")
      if fields.count == 2 && fields[0] == ref { return String(fields[1]) }
    }
    return ""
  }
  func cachedAfterFetch() throws -> String { try revision(tracking) }
  func cached() throws -> String {
    let base = try revision(tracking)
    if let expected = q.expectedBase, expected != base {
      throw Issue("The cached branch changed. Start a fresh sync.")
    }
    return base
  }
  private func counts(_ local: String, _ remote: String) throws -> (Int, Int) {
    let fields = try line(["rev-list", "--left-right", "--count", local + "..." + remote]).split(
      separator: "\t")
    guard fields.count == 2, let ahead = Int(fields[0]), let behind = Int(fields[1]) else {
      throw Issue("Could not compare branch histories.")
    }
    return (ahead, behind)
  }
  private func fetchReview() throws -> Review {
    let target = try origin()
    let base = try cached()
    let label =
      base.isEmpty
      ? "No local copy of this branch yet." : "Last known origin/\(q.branch)  ·  \(base.prefix(10))"
    return Review(
      tree: base, target: target, summary: label,
      detail:
        "Fetch only refs/heads/\(q.branch) into \(tracking).\nThe fetch leaves files, tags and submodules alone.\n"
        + (q.action == .sync
          ? "\nGuided fetch opens the next preview for approval. Sync can also publish local commits."
          : q.action == .pull
            ? "\nPull also fast-forwards a clean checkout when only origin is ahead. Never pushes."
            : ""))
  }
  private func fetch(_ seen: Review) throws -> String {
    // An explicit URL and empty refmap prevent extra configured mappings.
    try git([
      "fetch", "--progress", "--no-write-fetch-head", "--no-tags", "--no-prune",
      "--no-recurse-submodules", "--no-auto-maintenance", "--refmap=", seen.target, remoteRef + ":" + tracking,
    ])
    let base = try revision(tracking)
    guard !base.isEmpty else { throw Issue("No matching origin branch was fetched.") }
    let (ahead, behind) = try counts(q.head, base)
    return "Fetched \(base.prefix(10)) · \(ahead) ahead, \(behind) behind"
  }
  private func branchForMerge(_ base: String) -> String {
    "git-inbox/merge-\(q.head.prefix(16))-\(base.prefix(16))"
  }
  private func mergeTree(_ base: String) throws -> String {
    // The merge is simulated using commits alone. Never enter a conflicted checkout.
    var conflicted = false
    let report = try git(
      ["merge-tree", "--write-tree", "--name-only", q.head, base], accepting: [0, 1],
      onStatus: { conflicted = $0 != 0 })
    let lines = report.split(separator: "\n", omittingEmptySubsequences: false)
    guard let id = lines.first, id.count == q.head.count, id.allSatisfy({ $0.isHexDigit }) else {
      throw Issue("No merge result was produced.")
    }
    if conflicted {
      let paths = lines.dropFirst().prefix(while: { !$0.isEmpty }).prefix(15).joined(
        separator: "\n")
      throw Issue(
        "Conflicting changes. No files were touched. Resolve these paths separately:\n" + paths)
    }
    return String(id)
  }
  private func validCandidate(_ sha: String, _ base: String, _ tree: String) throws {
    guard !sha.isEmpty, try revision("refs/heads/" + branchForMerge(base)) == sha,
      try line(["show", "-s", "--format=%P %T", sha]) == q.head + " " + base + " " + tree
    else {
      throw Issue(
        "The prepared merge does not match both revisions and their merged files. Start a fresh sync."
      )
    }
  }
  func checkoutStatus() throws -> String {
    try git(["status", "--porcelain=v1", "--untracked-files=normal", "--ignore-submodules=none"])
  }
  private func mergeReview() throws -> Review {
    let target = try origin()
    let base = try cached()
    guard !base.isEmpty else { throw Issue("Fetch the origin branch first.") }
    let (ahead, behind) = try counts(q.head, base)
    guard behind > 0 else {
      throw Issue("No incoming commits. The local branch already includes origin.")
    }
    let status = try checkoutStatus()
    let tree: String
    var plan: Review.Plan
    var note: String
    if ahead == 0 {
      if !status.isEmpty {
        return try reconcileReview(base, target: target, status: status)
      }
      tree = try line(["rev-parse", base + "^{tree}"])
      plan = .fastForward
      note = "Fast-forward the clean checkout to \(base.prefix(10))."
    } else {
      tree = try mergeTree(base)
      let branch = branchForMerge(base)
      let existing = try revision("refs/heads/" + branch)
      if !existing.isEmpty {
        try validCandidate(existing, base, tree)
        plan = .reuse
        note = "Reuse the verified merge on \(branch)."
      } else if !status.isEmpty {
        plan = .isolate
        note =
          "Local changes detected. Create \(branch).\nLeave \(q.branch), staged files, untracked files and submodules untouched."
      } else {
        plan = .merge
        note = "Merge into the clean checkout on \(q.branch). Both histories are preserved."
      }
    }
    let log = try git(["log", "--format=%h  %s", q.head + ".." + base])
    let summary =
      "\(ahead) ahead · \(behind) behind · origin/\(q.branch) at \(base.prefix(10))\n\n" + note
      + "\n\nIncoming commits\n" + log
    let details = try git(diff + ["--stat", "--patch", q.head, tree])
    return Review(
      tree: tree, target: target, summary: summary, detail: details, plan: plan, incoming: base)
  }
  private func merge(_ seen: Review) throws -> String {
    let base = seen.incoming
    let branch = branchForMerge(base)
    let message = "Merge origin/" + q.branch + " into " + q.branch
    switch seen.plan {
    case .isolate:
      // Build a two-parent commit from exactly the reviewed tree. The real index is never used.
      let hooks = try line(["rev-parse", "--path-format=absolute", "--git-path", "hooks"])
      for hook in [
        "pre-merge-commit", "pre-commit", "prepare-commit-msg", "commit-msg", "post-commit",
        "post-merge",
      ] {
        let file = URL(fileURLWithPath: hooks).appendingPathComponent(hook).path
        if fm.isExecutableFile(atPath: file) {
          throw Issue(
            "This checkout uses " + hook + ". Use a clean checkout to run the normal merge hooks.")
        }
      }
      let sign = try git(["config", "--bool", "--get", "commit.gpgsign"], accepting: [0, 1])
        .hasPrefix("true")
      let sha = try line(
        ["commit-tree", seen.tree, "-p", q.head, "-p", base, "-m", message] + (sign ? ["-S"] : []))
      try checkHead()
      guard try cached() == base else { throw Issue("Origin changed. Review again.") }
      try git([
        "update-ref", "--no-deref", "-m", message, "refs/heads/" + branch, sha,
        String(repeating: "0", count: sha.count),
      ])
      try validCandidate(sha, base, seen.tree)
      return "Prepared \(sha.prefix(10)) on \(branch). Checkout unchanged"
    case .reuse:
      return "Reused the prepared merge on " + branch
    case .reconcile: return try applyReconciliation(seen)
    case .fastForward, .merge:
      let options = seen.plan == .fastForward ? ["--ff-only"] : ["--no-ff", "-m", message]
      try git(
        [
          "-c", "submodule.recurse=false", "merge", "--no-edit", "--no-autostash",
          "--no-overwrite-ignore",
        ] + options + [base])
      guard try line(["rev-parse", "HEAD^{tree}"]) == seen.tree else {
        throw Issue(
          "Merge completed with a different tree. Inspect the checkout before continuing.")
      }
      return "Updated " + q.branch + " to " + (try line(["rev-parse", "--short", "HEAD"]))
    case .basic: throw Issue("Missing merge plan.")
    }
  }
  private func pushReview() throws -> Review {
    let target = try origin()
    let base = try cached()
    guard !base.isEmpty else { throw Issue("No cached origin branch. Fetch first.") }
    if q.action.isolated { try validCandidate(source, base, mergeTree(base)) }
    if base == source {
      guard q.action.isTest else { throw Issue("Already at the cached origin revision.") }
      return Review(
        tree: base, target: target, summary: "The cached branch matches HEAD.",
        detail: "GitHub will be checked on approval.")
    }
    guard try line(["merge-base", base, source]) == base else {
      throw Issue("The branch has diverged. Start a sync to review a merge.")
    }
    let log = try git(["log", "--format=%h  %s", base + ".." + source])
    let changes = try git(diff + ["--stat", base, source])
    let patch = try git(diff + [base, source])
    let note =
      q.action.isolated
      ? "Prepared branch: " + branchForMerge(base)
        + "\nThe working checkout will stay on its current commit.\n\n" : ""
    return Review(tree: base, target: target, summary: note + log + "\n" + changes, detail: patch)
  }
  // Only the dry-run action can call this. Verify the branch separately on both sides.
  func testPush(_ seen: Review) throws -> String {
    guard q.action.isTest else { throw Issue("A dry-run request is required.") }
    let ref = "refs/heads/" + q.branch
    let remoteArgs = ["ls-remote", "--refs", "--exit-code", "origin", ref]
    let before = try line(remoteArgs)
    let parts = before.split(separator: "\t")
    guard parts.count == 2, String(parts[1]) == ref,
      parts[0].count == q.head.count, parts[0].allSatisfy({ $0.isHexDigit })
    else { throw Issue("GitHub did not return a unique branch revision.") }
    let base = String(parts[0])
    let output = try git([
      "-c", "core.hooksPath=/dev/null", "push", "--dry-run", "--porcelain",
      "--no-signed", "--no-verify", "--no-follow-tags", "--recurse-submodules=no",
      "origin", source + ":" + ref,
    ])
    guard try line(remoteArgs) == before else {
      throw Issue("The remote branch changed during the dry run. Refresh and review again.")
    }
    let updates = output.split(separator: "\n").filter { $0.contains("\t") }
    guard updates.count == 1, let result = updates.first, result.contains(":" + ref + "\t"),
      let flag = result.first, flag == " " || flag == "="
    else { throw Issue("Unexpected dry-run response. No push was requested.") }
    let verdict = flag == "=" ? "Already up to date" : "Would fast-forward to " + source.prefix(10)
    let mismatch = base == seen.tree ? "" : " The cached origin differs. Fetch before publishing."
    return "Dry run passed. " + verdict + ". Remote unchanged at " + base.prefix(10) + "."
      + mismatch
  }
  func review() throws -> Review {
    try checkHead()
    switch q.action {
    case .commit: return try commitReview()
    case .fetch, .sync, .pull: return try fetchReview()
    case .merge: return try mergeReview()
    default: return try pushReview()
    }
  }
  func approve(_ seen: Review) throws -> String {
    guard try review() == seen else {
      throw Issue("The reviewed changes or destination changed. Review again.")
    }
    switch q.action {
    case .commit:
      try git(["add", "-A", "--"] + q.files)
      try checkHead()
      guard try line(["write-tree"]) == seen.tree else {
        throw Issue("Index changed during staging. Check staged files before retrying.")
      }
      try git(["commit", "--cleanup=verbatim", "-m", q.message])
      return "Committed " + (try line(["rev-parse", "--short", "HEAD"]))
    case .sync, .pull, .fetch: return try fetch(seen)
    case .merge: return try merge(seen)
    case .dryRun, .testMerge:
      return try testPush(seen)
    case .push, .publishMerge:
      let live = try line(["ls-remote", "--refs", "--exit-code", "origin", remoteRef])
      guard live == seen.tree + "\t" + remoteRef else {
        throw Issue("GitHub changed. Fetch again before pushing.")
      }
      try git([
        "push", "--progress", "--no-follow-tags", "--recurse-submodules=no", "origin",
        source + ":refs/heads/" + q.branch,
      ])
      guard
        try line(["ls-remote", "--refs", "--exit-code", "origin", remoteRef]) == source + "\t"
          + remoteRef
      else {
        throw Issue("Push returned successfully but GitHub could not be verified. Fetch to check.")
      }
      return "Pushed and verified " + source.prefix(10)
        + (q.action.isolated ? ". Local checkout preserved" : "")
    }
  }

  // Prepare the next step, pinning the fetched revision and destination.
  func next(after seen: Review, result: String) throws -> Proposal? {
    guard q.action == .sync || q.action == .pull || q.guided == true else { return nil }
    guard try line(["symbolic-ref", "HEAD"]) == remoteRef else {
      throw Issue("Branch changed. Start a new sync.")
    }
    let head = try revision(remoteRef)
    let base = try revision(tracking)
    let next: Action
    var prepared: String?
    switch q.action {
    case .sync, .pull:
      guard head == q.head else { throw Issue("The local branch changed during fetch.") }
      let (ahead, behind) = try counts(head, base)
      if q.action == .pull && ahead > 0 { return nil }
      if behind > 0 { next = .merge } else if ahead > 0 { next = .dryRun } else { return nil }
    case .merge:
      guard base == seen.incoming else { throw Issue("Origin changed. Start a new sync.") }
      if seen.plan == .fastForward || seen.plan == .reconcile { return nil }
      if seen.plan == .isolate || seen.plan == .reuse {
        guard head == q.head else { throw Issue("The local branch changed.") }
        let sha = try revision("refs/heads/" + branchForMerge(base))
        try validCandidate(sha, base, seen.tree)
        prepared = sha
        next = .testMerge
      } else {
        guard
          try line(["show", "-s", "--format=%P %T", head]) == q.head + " " + base + " " + seen.tree
        else { throw Issue("Unexpected merge result. Check your branch.") }
        next = .dryRun
      }
    case .publishMerge:
      guard head == q.head, base == source else { return nil }
      next = .merge
    case .dryRun, .testMerge:
      guard head == q.head, base == seen.tree,
        result.hasPrefix("Dry run passed. Would fast-forward"),
        !result.contains("cached origin differs")
      else { return nil }
      prepared = q.candidate
      next = q.action.isolated ? .publishMerge : .push
    default: return nil
    }
    return Proposal(
      repo: q.repo, branch: q.branch, head: head, message: "", action: next, files: [],
      guided: q.action != .pull, expectedBase: base, expectedTarget: seen.target,
      candidate: prepared)
  }
}
