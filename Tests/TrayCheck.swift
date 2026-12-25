import AppKit
import SwiftUI

@main struct TrayCheck {
  @MainActor static func main() async throws {
    let fm = FileManager.default
    let dir = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(
      ".build/" + UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    _ = NSApplication.shared
    let cfg = dir.appendingPathComponent("preferences/settings.json")
    let workspace = Workspace(root: dir.path, owners: ["team-name"])
    try workspace.save(to: cfg)
    let loaded = try Workspace.load(cfg)
    precondition(loaded == workspace && workspace.permits("git@github.com:Team-Name/project.git"))
    precondition(!workspace.permits("git@github.com:another/project.git"))
    precondition(!workspace.permits("git@github.com:team-name/project.git\nother"))
    precondition(!workspace.permits("git@github.com:team-name/nested/path"))
    precondition(!Workspace(root: dir.path, owners: []).permits("git@github.com:team-name/repo"))
    precondition(Workspace.sharedSuffix(dir.path) != Workspace.sharedSuffix(Workspace.legacy))
    precondition((try? Workspace(root: "/", owners: []).validate()) == nil)
    precondition((try? Workspace(root: dir.path, owners: ["*"]).validate()) == nil)
    print("PASS saved workspace, owner allowlist, private shared namespaces and invalid settings")
    Workspace.current = loaded
    let inbox = Inbox(queue: dir)
    let nested = Workspace(
      root: dir.path, owners: [], additionalRoots: [cfg.deletingLastPathComponent().path])
    precondition((try? nested.validate()) == nil)
    let otherRoot = dir.appendingPathComponent("SecondWorkspace")
    try fm.createDirectory(at: otherRoot, withIntermediateDirectories: false)
    let multi = Workspace(
      root: otherRoot.path, owners: loaded.owners,
      additionalRoots: [cfg.deletingLastPathComponent().path])
    try multi.save(to: cfg)
    let restored = try Workspace.load(cfg)
    precondition(restored == multi && restored.roots.count == 2)
    print("PASS 0.9 migration and multi-folder settings round trip")
    precondition(inbox.pending.isEmpty)
    let item = Proposal(
      repo: "my-helpers/example", branch: "main", head: "", message: "Add the image picker",
      action: .commit, files: ["Sources/Picker.swift"])
    let url = dir.appendingPathComponent(UUID().uuidString + ".json")
    try JSONEncoder().encode(item).write(to: url, options: .atomic)
    inbox.refresh()
    precondition(inbox.pending.count == 1)
    let ticket = inbox.pending[0]
    func render(_ name: String, box: Inbox? = nil) throws {
      let view = NSHostingView(
        rootView: Tray(box: box ?? inbox).background(Color(nsColor: .windowBackgroundColor)))
      view.setFrameSize(view.fittingSize)
      view.layoutSubtreeIfNeeded()
      precondition(view.bounds.width >= 400 && view.bounds.height > 100)
      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
      view.cacheDisplay(in: view.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: ".build/" + name + ".png"))
      print("PASS", name, view.bounds)
    }
    Workspace.current = nil
    inbox.settingUp = true
    inbox.setupDraft.roots = ["/Projects/Personal", "/Projects/Team", "/Volumes/Work/Research"]
    try render("setup")
    inbox.settingUp = false
    Workspace.current = loaded
    try render("waiting")
    inbox.selected = ticket
    inbox.review = Review(
      tree: "", target: "",
      summary: "Sources/Picker.swift | 2 +-\n 1 file changed, 1 insertion(+), 1 deletion(-)\n",
      detail:
        "diff --git a/Sources/Picker.swift b/Sources/Picker.swift\n@@ -1,2 +1,2 @@\n import SwiftUI\n-let label = \"Open\"\n+let label = \"Choose photo\"\n"
    )
    try render("review")
    inbox.review = nil
    let demoPush = Proposal(
      repo: "sample", branch: "main", head: String(repeating: "a", count: 40),
      message: "", action: .push, files: [])
    inbox.selected = Ticket(id: ticket.id, proposal: demoPush, url: ticket.url)
    inbox.busy = true
    let activity = inbox.activity
    precondition(!activity.begin(["diff", "private"], repo: "sample"))
    precondition(activity.begin(["push", "origin", "main"], repo: "sample"))
    var reader = GitActivity.Reader(activity, stream: 1)
    reader.feed(Data("ok 1 - reads files\nnot ok 2 - missing path\n".utf8))
    precondition(activity.snapshot().tests.failed == 1)
    reader.feed(Data("Running 3 tests using 1 worker\r\n".utf8))
    for byte in "\u{1b}[32m✓\u{1b}[0m  1 browser.spec.js › opens the café (2s)\n".utf8 {
      reader.feed(Data([byte]))
    }
    reader.feed(Data("  ✓  2 browser.spec.js › switches views (1s)\n".utf8))
    let live = activity.snapshot()
    precondition(live.tests.total == 3 && live.tests.completed == 2 && live.tests.failed == 0)
    precondition(live.output.contains("café") && !live.output.contains("\u{1b}"))
    try render("live-output")
    reader.feed(Data("  ✘  3 browser.spec.js › offline (1s)\n".utf8))
    precondition(activity.snapshot().tests.failed == 1)
    reader.feed(Data("Writing objects: 10%\rWriting objects: 70%".utf8))
    precondition(activity.snapshot().output.hasSuffix("70%"))
    precondition(!activity.snapshot().output.contains("10%"))
    reader.feed(Data("\n[1/8] another suite\r".utf8))
    precondition(activity.snapshot().tests.current == 1)
    reader.feed(Data("[2/8] next test\n".utf8))
    precondition(activity.snapshot().tests.current == 2 && activity.snapshot().tests.failed == 0)
    reader.feed(Data(String(repeating: "another line\n", count: 150).utf8))
    reader.finish()
    precondition(activity.snapshot().output.split(separator: "\n").count == 120)
    inbox.busy = false
    try render("last-output")
    inbox.busy = true
    precondition(inbox.activity.snapshot().output.isEmpty)
    inbox.busy = false
    print("PASS split UTF-8, ANSI, CR updates, TAP, Playwright and bounded display")
    inbox.selected = ticket
    inbox.finish(ticket, "Dismissed")
    precondition(inbox.history.count == 1 && inbox.pending.isEmpty)
    inbox.refresh()
    precondition(inbox.history.count == 1 && inbox.pending.isEmpty)
    try render("empty")
    print("PASS receipt and refresh")
    let extra = dir.appendingPathComponent("other")
    let both = Inbox(queue: dir, shared: extra)
    try both.enqueue(item, in: extra)
    precondition(both.pending.count == 1 && both.history.count == 1)
    let second = both.pending[0]
    precondition(second.url.deletingLastPathComponent().path == extra.path)
    both.finish(second, "Dismissed")
    precondition(both.pending.isEmpty && both.history.count == 2)
    precondition(fm.fileExists(atPath: second.url.appendingPathExtension("result").path))
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extra.path)
    both.refresh()
    precondition(both.history.count == 1 && !both.warning.isEmpty)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: extra.path)
    let target = dir.appendingPathComponent("real")
    try fm.moveItem(at: extra, to: target)
    try fm.createSymbolicLink(at: extra, withDestinationURL: target)
    both.refresh()
    precondition(both.history.count == 1 && !both.warning.isEmpty)
    print("PASS private shared inbox, independent history, receipts, mode and symlink rejection")
    if let live = ProcessInfo.processInfo.environment["INBOX_TEST_TICKET"] {
      let submitted = try Ticket.read(URL(fileURLWithPath: live).resolvingSymlinksInPath())
      let watcher = Inbox()
      precondition(watcher.pending.contains(submitted))
      precondition(submitted.url.resolvingSymlinksInPath().path == submitted.url.path)
      guard submitted.proposal.message == "Shared inbox smoke test",
        submitted.proposal.repo.hasPrefix("tmp/inbox-demo-"),
        submitted.url.deletingLastPathComponent().path == Inbox.sharedDirectory.path
      else { throw Issue("Unexpected test ticket") }
      let preview = try Repository(submitted.proposal).review()
      precondition(preview.detail.contains("Queue smoke test"))
      watcher.finish(submitted, "Dismissed")
      precondition(watcher.history.contains(where: { $0.id == submitted.id }))
      print("PASS live shared queue watch and receipt")
    }
    if let name = ProcessInfo.processInfo.environment["PREVIEW_GROUP"] {
      let watcher = Inbox()
      guard let group = watcher.groups.first(where: { $0.url.lastPathComponent == name }) else {
        throw Issue("No matching group: " + watcher.warning)
      }
      try render("batch-list", box: watcher)
      watcher.startGroup(group)
      while watcher.busy { try await Task.sleep(nanoseconds: 100_000_000) }
      guard let reviewed = watcher.batchReview, reviewed.previews.count == group.count else {
        throw Issue("No preview: " + watcher.error)
      }
      try render("batch-review", box: watcher)
      watcher.groupSelection = 0
      try render("batch-diff", box: watcher)
      print("PASS actual local batch previews", group.count, group.completed)
    }
    let sample = dir.appendingPathComponent("threads")
    try fm.createDirectory(at: sample, withIntermediateDirectories: false)
    let probe = sample.appendingPathComponent(UUID().uuidString + ".probe")
    try Data("ping".utf8).write(to: probe)
    let demo = Inbox(queue: sample)
    let response = try String(contentsOf: probe.appendingPathExtension("result"), encoding: .utf8)
    precondition(response.hasPrefix("Git Inbox ") && demo.gitCount == 0 && demo.history.isEmpty)
    print("PASS app responds to connectivity probe without queuing Git work")
    func send(_ q: ThreadRequest) throws -> ThreadItem {
      let url = sample.appendingPathComponent(UUID().uuidString.lowercased() + ".inbox")
      try JSONEncoder().encode(q).write(to: url, options: .atomic)
      return try ThreadItem.read(url)
    }
    let stamp = "2026-12-24T12:34:56Z"
    let alert = try send(
      ThreadRequest(
        kind: .notify, thread: "Calendar · event editor", title: "input",
        text: "Should the first day of the week follow the system setting?", date: stamp,
        members: []))
    let permission = try send(
      ThreadRequest(
        kind: .notify, thread: "Gallery · photo export", title: "access",
        text: "Please grant Photos access in the simulator to test the export.", date: stamp,
        members: []))
    let member = BranchSpec(
      repo: "demo/calendar", base: String(repeating: "a", count: 40), branch: "feature/keyboard",
      head: String(repeating: "b", count: 40))
    let umbrella = BranchSpec(repo: "demo", base: member.base, branch: "main", head: member.base)
    let thread = try send(
      ThreadRequest(
        kind: .review, thread: "Calendar improvements",
        title: "Navigate the calendar with arrow keys",
        text:
          "Move between days without using the mouse. Keep the selected date visible when navigating across months.\n\nVerified with keyboard navigation tests.",
        date: stamp, members: [member, umbrella]))
    demo.refresh()
    precondition(demo.showingAttention && demo.gitCount == 1 && demo.alerts.count == 2)
    try render("attention", box: demo)
    let badge = TrayBadge.image(2, 16)
    precondition(!badge.isTemplate)
    try NSBitmapImageRep(data: badge.tiffRepresentation!)!.representation(
      using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/badge.png"))
    demo.closeThread(alert)
    let receipt = try alert.finished()
    precondition(demo.alerts.count == 1 && receipt?.result.hasPrefix("Acknowledged") == true)
    try permission.respond("Resolved")
    demo.refresh()
    precondition(demo.alerts.isEmpty && !demo.showingAttention && demo.requests == [thread])
    try render("branch-queue", box: demo)
    let component = BranchPlan(
      spec: member, checkout: "refs/heads/main", tree: "",
      commits: [
        Change(id: "f957a625cf", subject: "Support arrow keys in the month view"),
        Change(id: "be89e94023", subject: "Test moving between months"),
      ], diff: "+selectedDate = nextDay", canRemove: true, fastForward: true)
    let primary = BranchPlan(
      spec: umbrella, checkout: "refs/heads/main", tree: "", commits: [], diff: "",
      canRemove: false, fastForward: true)
    demo.threadItem = thread
    demo.mergePlan = MergePlan(
      item: thread, branches: [component, primary], history: "Test",
      pins: [Pin(path: "calendar", index: 0, previous: member.base)])
    try render("pull-review", box: demo)
    demo.threadDiff = component.diff
    demo.diffTitle = "Calendar · changes"
    try render("commit-diff", box: demo)
    let expanded = ReviewWindow.make(for: demo)
    precondition(expanded.styleMask.contains([.resizable, .closable]))
    func diffSize(_ view: NSView) -> NSSize? {
      if let scroll = view as? NSScrollView, scroll.documentView is NSTextView {
        return scroll.bounds.size
      }
      for child in view.subviews {
        if let size = diffSize(child) { return size }
      }
      return nil
    }
    let host = expanded.contentView!
    func resize(_ width: CGFloat, _ height: CGFloat) -> NSSize {
      expanded.setContentSize(NSSize(width: width, height: height))
      host.layoutSubtreeIfNeeded()
      return diffSize(host) ?? .zero
    }
    let small = resize(780, 570)
    let large = resize(1060, 780)
    print("Window diff sizes", small, large)
    precondition(small.width > 640 && large.width > small.width && large.height > small.height)
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: ".build/window-diff.png"))
    for showingSetup in [true, false] {
      demo.settingUp = showingSetup
      await Task.yield()
      host.layoutSubtreeIfNeeded()
      precondition(host.bounds.size == NSSize(width: 1060, height: 780))
      precondition(host.subviews.first?.bounds.size == host.bounds.size)
    }
    precondition(diffSize(host) == large)
    print("PASS window keeps its size through settings and back")
    expanded.close()
    precondition(demo.threadDiff == component.diff && demo.threadItem == thread)
    print("PASS expanded diff resizes and closing keeps the active review")
    demo.closeThread(thread)
    precondition(demo.gitCount == 0 && demo.history.count == 3 && demo.atHome)
    print("PASS thread counts, acknowledgement, resolution, review, decline")
    let prior = try send(thread.message)
    demo.refresh()
    demo.threadItem = prior
    let locked = try prior.lockDecision()
    precondition((try? prior.lockDecision()) == nil)
    try locked.close()
    let newID = UUID().uuidString.lowercased()
    let replacementURL = sample.appendingPathComponent(newID + ".inbox")
    var replacement = prior.message
    replacement.supersedes = prior.url.deletingPathExtension().lastPathComponent.lowercased()
    try JSONEncoder().encode(replacement).write(to: replacementURL)
    precondition((try? ThreadItem.read(replacementURL)) == nil)
    try prior.respond("Superseded by " + newID)
    demo.refresh()
    precondition(demo.atHome && demo.requests.count == 1 && demo.requests.first?.url == replacementURL)
    try render("superseding-review", box: demo)
    let active = try ThreadItem.read(replacementURL)
    demo.threadItem = active
    try active.respond("Retracted")
    demo.refresh()
    precondition(demo.requests.isEmpty && demo.atHome && demo.notice.hasPrefix("Retracted"))
    print("PASS decision lock, incomplete replacement, superseded preview and retracted review")
    let packaged = BranchSpec(
      repo: "demo/calendar", base: member.base, branch: "main", head: member.head,
      bundle: String(repeating: "e", count: 64))
    let bundled = try send(
      ThreadRequest(
        kind: .bundle, thread: "Calendar improvements",
        title: "Keyboard navigation from a separate clone",
        text: "Review the committed changes from the working copy.", date: stamp,
        members: [packaged]))
    demo.refresh()
    demo.threadItem = bundled
    let plan = BranchPlan(
      spec: packaged, checkout: "refs/heads/main", tree: "", commits: component.commits,
      diff: component.diff, canRemove: false, fastForward: true)
    demo.mergePlan = MergePlan(item: bundled, branches: [plan], history: "Test", pins: [])
    try render("bundle-review", box: demo)
    demo.mergePlan?.matching = MatchingEdits(
      commit: "379aa78cb3", fileCount: 255, remaining: "+example",
      gitlinks: ["vendor/analytic": "160000 commit " + member.head])
    try render("matching-review", box: demo)
    demo.closeThread(bundled)
    let merged = try send(thread.message)
    try merged.respond("Merged into main · demo/calendar abc123, demo def456")
    demo.refresh()
    precondition(demo.recentMerges.map(\.name) == ["demo/calendar", "demo"] && demo.gitCount == 0)
    demo.syncFeedback[demo.recentMerges[0]] = "Synced"
    demo.syncFeedback[demo.recentMerges[1]] = "No remote configured"
    demo.notice = "Synced · demo/calendar · main\nFetched abc123 · 0 ahead, 0 behind · Up to date"
    try render("recent", box: demo)
    let dry = Proposal(
      repo: "example-org", branch: "main", head: String(repeating: "a", count: 40), message: "",
      action: .dryRun, files: [])
    try JSONEncoder().encode(dry).write(to: url, options: .atomic)
    inbox.refresh()
    inbox.reset()
    inbox.selected = inbox.pending.first!
    inbox.review = Review(
      tree: "", target: "git@github.com:example-org/example-org.git", summary: "Sample push test",
      detail: "")
    try render("dry-run")
    for action: Action in [.sync, .pull, .merge, .publishMerge] {
      let item = Proposal(
        repo: "example-org", branch: "main", head: String(repeating: "e", count: 40), message: "",
        action: action, files: [],
        candidate: action.isolated ? String(repeating: "b", count: 40) : nil)
      try JSONEncoder().encode(item).write(to: url, options: .atomic)
      inbox.reset()
      inbox.refresh()
      inbox.selected = inbox.pending.first!
      inbox.review = Review(
        tree: "", target: "git@github.com:example-org/example-org.git",
        summary: "2 ahead · 6 behind · origin/main", detail: "Test preview",
        plan: action == .merge ? .isolate : .basic)
      try render(action.rawValue)
      if action == .merge {
        inbox.review = Review(
          tree: "", target: "git@github.com:example-org/example-org.git", summary: "Keep edits",
          detail: "Test preview", plan: .reconcile)
        try render("reconcile")
      }
    }
  }
}
