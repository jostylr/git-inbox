import AppKit
import SwiftUI

extension Action {
  var title: String {
    switch self {
    case .commit: return "Commit"
    case .fetch: return "Fetch from origin"
    case .sync: return "Sync · Can push"
    case .pull: return "Pull only"
    case .merge: return "Merge from origin"
    case .dryRun: return "Push dry run only"
    case .testMerge: return "Test prepared merge"
    case .push: return "Push to origin"
    case .publishMerge: return "Push prepared merge"
    }
  }
  var icon: String {
    switch self {
    case .commit: return "doc.badge.plus"
    case .fetch, .sync, .pull: return "arrow.down.circle"
    case .merge: return "arrow.triangle.merge"
    case .dryRun, .testMerge: return "checkmark.shield"
    case .push, .publishMerge: return "arrow.up.circle"
    }
  }
  func button(_ plan: Review.Plan) -> String {
    switch self {
    case .commit: return "Approve local commit"
    case .fetch: return "Fetch from GitHub"
    case .pull: return "Pull only"
    case .sync: return "Fetch step by step"
    case .merge:
      switch plan {
      case .isolate: return "Create separate merge branch"
      case .reuse: return "Use prepared merge"
      case .fastForward: return "Fast-forward checkout"
      case .reconcile: return "Update and keep my edits"
      default: return "Merge into local branch"
      }
    case .dryRun, .testMerge: return "Run dry run only"
    case .push, .publishMerge: return "Approve push to GitHub"
    }
  }
}

@MainActor final class Inbox: ObservableObject {
  @Published var alerts: [ThreadItem] = []
  @Published var requests: [ThreadItem] = []
  @Published var attentionTab: Bool?
  @Published var threadItem: ThreadItem?
  @Published var mergePlan: MergePlan?
  @Published var deleteSources = false
  @Published var threadProgress = ""
  @Published var threadDiff: String?
  @Published var diffTitle = ""
  @Published var pending: [Ticket] = []
  @Published var recentMerges: [RepoLocation] = []
  @Published var syncFeedback: [RepoLocation: String] = [:]
  @Published var syncProgress = ""
  @Published var history: [Receipt] = []
  @Published var selected: Ticket?
  @Published var review: Review?
  private(set) var activity = GitActivity()
  @Published var busy = false {
    didSet {
      if busy { activity = GitActivity() } else { activity.finish() }
    }
  }
  @Published var error = ""
  @Published var notice = ""
  @Published var warning = ""
  @Published var showLog = false
  @Published var groups: [PushGroup] = []
  @Published var batchReview: BatchReview?
  @Published var groupSelection: Int?
  @Published var activeGroup: PushGroup?
  @Published var groupProgress = ""
  @Published var stopGroup = false
  private var timer: Timer?
  var setupDraft = SetupDraft()
  @Published var settingUp = false
  static var sharedDirectory: URL { InboxFolder(root: Repository.root).shared! }
  var folders: [InboxFolder]
  var queue: URL { folders[0].queue }
  var shared: URL? { folders[0].shared }
  func folder(for directory: URL) throws -> InboxFolder {
    guard
      let folder = folders.first(where: {
        $0.directories.contains(where: { $0.path == directory.path })
      }),
      Workspace.available(folder.root.path)
    else { throw Issue("The repository folder is unavailable or no longer allowed.") }
    return folder
  }
  func label(_ location: RepoLocation) -> String {
    guard folders.count > 1 else {
      return location.name == "." ? location.root.lastPathComponent : location.name
    }
    let leaf = location.root.lastPathComponent
    let same = folders.filter { $0.root.lastPathComponent == leaf }
    let prefix = same.count > 1 ? location.root.path : leaf
    return location.name == "." ? prefix : prefix + " › " + location.name
  }
  func label(_ name: String, in file: URL) -> String {
    guard let folder = try? folder(for: file.deletingLastPathComponent()),
      let loc = try? RepoLocation.resolve(name, from: folder.root)
    else { return "Unavailable folder" }
    return label(loc)
  }
  func isShared(_ url: URL) -> Bool {
    folders.contains { $0.shared?.path == url.deletingLastPathComponent().path }
  }

  init(queue: URL? = nil, shared: URL? = nil) {
    if let queue {
      folders = [InboxFolder(root: Repository.root, queue: queue, shared: shared)]
    } else {
      folders = InboxFolder.configured()
    }
    settingUp = queue == nil && Workspace.current == nil
    if settingUp && FileManager.default.fileExists(atPath: Workspace.file.path) {
      error = "Check your saved settings and reconnect the repository folder before continuing."
    }
    refresh()
    timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
  }
  func checkDirectory(_ dir: URL, create: Bool = false) throws {
    let folder = try folder(for: dir)
    guard dir.resolvingSymlinksInPath().path == dir.path
    else {
      throw Issue("An inbox path is outside the allowed locations or is a symbolic link.")
    }
    let fm = FileManager.default
    if create && !fm.fileExists(atPath: dir.path) {
      try fm.createDirectory(
        at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    if dir.path == folder.shared?.path && fm.fileExists(atPath: dir.path) {
      let attr = try fm.attributesOfItem(atPath: dir.path)
      guard attr[.type] as? FileAttributeType == .typeDirectory,
        (attr[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
        (attr[.posixPermissions] as? NSNumber)?.intValue == 0o700
      else {
        throw Issue("Shared inbox must be your own private directory with permissions 0700.")
      }
    }
  }
  func refresh() {
    guard !busy, !settingUp else { return }
    let fm = FileManager.default
    var tickets = [Ticket]()
    var results = [Receipt]()
    var origins = [String: String]()
    var merged = [(Date, [RepoLocation])]()
    var invalid = 0
    var issues = [String]()
    var foundGroups = [PushGroup]()
    var messages = [ThreadItem]()
    for source in folders {
      guard Workspace.available(source.root.path) else {
        issues.append("Folder unavailable · " + source.root.path)
        continue
      }
      for queue in source.directories {
        do {
          try checkDirectory(queue)
          if fm.fileExists(atPath: queue.path) {
            let files = try fm.contentsOfDirectory(
              at: queue, includingPropertiesForKeys: [.contentModificationDateKey],
              options: .skipsHiddenFiles)
            // Answer a short-lived connectivity probe without invoking Git or adding a decision.
            for entry in files where entry.pathExtension == "probe" {
              guard UUID(uuidString: entry.deletingPathExtension().lastPathComponent) != nil,
                (try? ThreadItem.bytes(entry, 4)) == Data("ping".utf8)
              else { continue }
              let answer = entry.appendingPathExtension("result")
              let version =
                Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                ?? "test"
              if !fm.fileExists(atPath: answer.path) {
                try? Data(("Git Inbox " + version).utf8).write(
                  to: answer, options: .withoutOverwriting)
              }
            }
            for entry in files where entry.pathExtension == "inbox" {
              let url = queue.appendingPathComponent(entry.lastPathComponent, isDirectory: false)
              do {
                let item = try ThreadItem.read(url)
                if let done = try item.finished() {
                  results.append(done)
                  origins[done.id] = source.root.path
                  if done.result.hasPrefix("Merged into main · ") {
                    merged.append(
                      (
                        done.date,
                        item.message.members.compactMap {
                          try? RepoLocation.resolve($0.repo, from: source.root)
                        }
                      ))
                  }
                } else {
                  messages.append(item)
                }
              } catch { invalid += 1 }
            }
            let firstResult = results.count
            var all = [Ticket]()
            // Foundation lists /tmp items as /private/tmp on macOS. Keep the
            // validated directory spelling without resolving an individual symlink.
            for entry in files where entry.pathExtension == "json" {
              let url = queue.appendingPathComponent(entry.lastPathComponent, isDirectory: false)
              guard let t = try? Ticket.read(url) else {
                invalid += 1
                continue
              }
              all.append(t)
              let reply = url.appendingPathExtension("result")
              if let attr = try? reply.resourceValues(forKeys: [
                .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
              ]),
                attr.isRegularFile == true, attr.isSymbolicLink == false,
                (attr.fileSize ?? Int.max) < 16384,
                let data = try? Data(contentsOf: reply),
                let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
                receipt.id == t.id
              {
                results.append(receipt)
                origins[receipt.id] = source.root.path
                if t.proposal.action == .merge, t.proposal.branch == "main",
                  receipt.result.hasPrefix("Updated main to ")
                {
                  merged.append(
                    (receipt.date, [RepoLocation(root: source.root, name: t.proposal.repo)]))
                }
              } else {
                tickets.append(t)
              }
            }
            for f in files where f.pathExtension == "gitbatch" {
              do {
                let manifest = queue.appendingPathComponent(f.lastPathComponent, isDirectory: false)
                if let group = try PushGroup.resolve(
                  manifest, all: all, results: Array(results.dropFirst(firstResult)),
                  directProject: fm.fileExists(
                    atPath: source.root.appendingPathComponent(".git").path)
                    ? source.root.lastPathComponent : nil)
                {
                  foundGroups.append(group)
                }
              } catch { issues.append(error.localizedDescription) }
            }
          }
        } catch { issues.append(error.localizedDescription) }
      }
    }
    if invalid > 0 { issues.append("Ignored \(invalid) invalid request file(s).") }
    warning = issues.joined(separator: " ")
    var unique = Set<String>()
    let next = tickets.filter { unique.insert($0.id).inserted }.sorted { $0.id < $1.id }
    if groups != foundGroups { groups = foundGroups }
    if let b = batchReview, !groups.contains(b.group) {
      reset()
      error = "The batch changed. Review the remaining requests again."
    }
    if pending != next { pending = next }
    let current = messages.filter { unique.insert($0.id).inserted }.sorted {
      $0.message.date == $1.message.date ? $0.id < $1.id : $0.message.date > $1.message.date
    }
    let notices = current.filter { $0.message.kind == .notify }
    let reviews = current.filter { $0.message.kind != .notify }
    if alerts != notices {
      if notices.isEmpty || alerts.isEmpty { attentionTab = nil }
      alerts = notices
    }
    if requests != reviews { requests = reviews }
    if let item = threadItem, !requests.contains(item) {
      reset()
      if let receipt = results.first(where: { $0.id == item.id }) {
        notice = receipt.result
      } else {
        error = "This review was replaced or closed."
      }
    }
    var names = Set<RepoLocation>()
    let recent = merged.sorted { $0.0 > $1.0 }.flatMap { $0.1 }.filter { names.insert($0).inserted }
    if recentMerges != recent { recentMerges = recent }
    history = results.map { entry in
      guard folders.count > 1, let folder = origins[entry.id] else { return entry }
      return Receipt(id: entry.id, result: entry.result + "\n" + folder, date: entry.date)
    }.sorted { $0.date > $1.date }
    if let t = selected, !pending.contains(t) {
      reset()
      error = "This request was removed or replaced."
    }
  }
  func reset() {
    threadItem = nil
    mergePlan = nil
    deleteSources = false
    threadProgress = ""
    threadDiff = nil
    diffTitle = ""
    batchReview = nil
    groupSelection = nil
    selected = nil
    review = nil
    error = ""
    notice = ""
    syncProgress = ""
    showLog = false
  }
  func saveReceipt(_ t: Ticket, _ text: String) throws {
    try checkDirectory(t.url.deletingLastPathComponent())
    guard try Ticket.read(t.url) == t else {
      throw Issue("The request changed before a receipt could be saved.")
    }
    let receipt = Receipt(id: t.id, result: text, date: Date())
    try JSONEncoder().encode(receipt).write(
      to: t.url.appendingPathExtension("result"), options: .atomic)
  }
  func finish(_ t: Ticket, _ result: String) {
    let text = result + " · " + t.proposal.repo + " / " + t.proposal.branch
    reset()
    notice = result + " · " + label(t.proposal.repo, in: t.url) + " / " + t.proposal.branch
    do {
      try saveReceipt(t, text)
    } catch {
      self.error =
        "Could not save receipt. Check Git before retrying. " + error.localizedDescription
    }
    refresh()
  }
  func enqueue(_ proposal: Proposal, in directory: URL? = nil) throws {
    let queue = directory ?? self.queue
    try checkDirectory(queue, create: true)
    try proposal.validate()
    if pending.contains(where: {
      $0.proposal == proposal && $0.url.deletingLastPathComponent().path == queue.path
    }) {
      return
    }
    try JSONEncoder().encode(proposal).write(
      to: queue.appendingPathComponent(UUID().uuidString + ".json"), options: .atomic)
    refresh()
  }

  func chooseRepo(in source: InboxFolder) {
    let panel = NSOpenPanel()
    panel.directoryURL = source.root
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Sync"
    panel.message =
      "Select a trusted repository under \(source.root.path). Sync may fast-forward the current branch or test and push its local commits to origin."
    NSApp.activate(ignoringOtherApps: true)
    panel.begin { [weak self] response in
      guard response == .OK, let url = panel.url?.resolvingSymlinksInPath(), let self else {
        return
      }
      do {
        let prefix = source.root.path + "/"
        guard url.path == source.root.path || url.path.hasPrefix(prefix),
          FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path)
        else {
          throw Issue("Choose a repository inside the configured folder.")
        }
        self.startSync(
          url.path == source.root.path ? "." : String(url.path.dropFirst(prefix.count)),
          root: source.root, requireMain: false)
      } catch { self.error = error.localizedDescription }
    }
  }

  func startSync(_ name: String, root: URL = Repository.root, requireMain: Bool = true) {
    guard !busy, let folder = folders.first(where: { $0.root.path == root.path }) else { return }
    reset()
    let location = RepoLocation(root: root, name: name)
    syncFeedback[location] = nil
    do {
      let p = try Repository.syncProposal(name, requireMain: requireMain, root: root)
      try enqueue(p, in: folder.queue)
      let t = try pendingTicket(p, in: folder.queue)
      run(t, sync: true)
    } catch {
      self.error = label(location) + " · " + error.localizedDescription
      syncFeedback[location] = error.localizedDescription
    }
  }

  private func pendingTicket(_ p: Proposal, in dir: URL) throws -> Ticket {
    guard
      let t = pending.first(where: {
        $0.proposal == p && $0.url.deletingLastPathComponent().path == dir.path
      })
    else { throw Issue("Could not locate the queued request.") }
    return t
  }

  func run(_ t: Ticket, approved: Review? = nil, sync: Bool = false, previous: String = "") {
    guard !busy else { return }
    busy = true
    error = ""
    notice = previous
    selected = t
    review = nil
    syncProgress = ""
    Task {
      do {
        try checkDirectory(t.url.deletingLastPathComponent())
        let root = try folder(for: t.url.deletingLastPathComponent()).root
        let location = RepoLocation(root: root, name: t.proposal.repo)
        if t.proposal.branch == "main", sync || approved != nil {
          syncFeedback[location] = nil
        }
        let result: (Review?, SyncOutcome?) = try await activity.perform {
          try t.checkPending()
          let repo = try Repository(t.proposal, root: root)
          if sync || (approved != nil && t.proposal.action == .pull) {
            return (
              nil,
              try repo.sync(ticket: t, reviewed: approved) { progress in
                Task { @MainActor in
                  if self.busy && self.selected == t { self.syncProgress = progress }
                }
              }
            )
          }
          if let approved {
            let status = try repo.approve(approved)
            do {
              return (
                nil,
                SyncOutcome(status: status, next: try repo.next(after: approved, result: status))
              )
            } catch {
              return (
                nil,
                SyncOutcome(
                  status: status + ". Follow-up paused.", problem: error.localizedDescription)
              )
            }
          }
          return (try repo.review(), nil)
        }
        busy = false
        if let result = result.1 {
          let synced =
            result.synced
            || (t.proposal.action == .push && t.proposal.guided == true && result.problem == nil)
          let heading = "Synced · " + label(location) + " · " + t.proposal.branch
          finish(t, (synced ? "Synced · " : "") + result.status)
          if synced { notice = heading + "\n" + result.status }
          if t.proposal.branch == "main" {
            if synced {
              syncFeedback[location] = "Synced"
            } else if t.proposal.action == .sync && (result.next != nil || result.problem != nil) {
              syncFeedback[location] = "Sync paused"
            }
          }
          if let problem = result.problem { self.error = problem }
          if let next = result.next, self.error.isEmpty {
            do {
              let directory = t.url.deletingLastPathComponent()
              try enqueue(next, in: directory)
              run(try pendingTicket(next, in: directory), previous: notice)
            } catch {
              self.error =
                "Step completed. Could not open the next review. " + error.localizedDescription
            }
          }
        } else {
          review = result.0
          refresh()
        }
      } catch {
        busy = false
        if approved != nil && t.proposal.action.isTest {
          let msg = error.localizedDescription
          let known = [
            "Permission denied (publickey)", "Could not resolve hostname",
            "Host key verification failed", "Repository not found", "non-fast-forward",
            "fetch first", "Connection timed out", "Operation not permitted",
            "remote branch changed",
          ]
          let reason =
            known.first { msg.localizedCaseInsensitiveContains($0) } ?? "See Git Inbox for details"
          finish(t, "Dry run failed. " + reason)
        }
        self.error = label(t.proposal.repo, in: t.url) + " · " + error.localizedDescription
        if sync, t.proposal.branch == "main",
          let owner = try? folder(for: t.url.deletingLastPathComponent())
        {
          syncFeedback[RepoLocation(root: owner.root, name: t.proposal.repo)] =
            error.localizedDescription
        }
        if approved != nil && !t.proposal.action.isTest {
          self.error += "\nCheck the repository before retrying."
        }
        if approved != nil && t.proposal.action == .commit {
          self.error += "\nCheck the index before retrying. Files may be staged."
        }
      }
    }
  }
}

struct DiffView: NSViewRepresentable {
  let value: String
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    scroll.hasHorizontalScroller = true
    let text = scroll.documentView as! NSTextView
    text.isEditable = false
    text.isSelectable = true
    text.isHorizontallyResizable = true
    text.textContainerInset = NSSize(width: 10, height: 8)
    text.textContainer?.widthTracksTextView = false
    text.textContainer?.containerSize = NSSize(width: 1_000_000, height: 1_000_000)
    text.backgroundColor = .textBackgroundColor
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let text = scroll.documentView as? NSTextView, text.string != value else { return }
    let styled = NSMutableAttributedString()
    value.enumerateSubstrings(in: value.startIndex..., options: .byLines) { line, _, _, _ in
      let line = line ?? ""
      let heading = line.hasPrefix("diff --git ") || line.hasPrefix("@@")
      let color: NSColor =
        heading
        ? .systemBlue
        : line.hasPrefix("+")
          ? .systemGreen.blended(withFraction: 0.26, of: .textColor) ?? .systemGreen
          : line.hasPrefix("-")
            ? .systemRed.blended(withFraction: 0.18, of: .textColor) ?? .systemRed : .textColor
      styled.append(
        NSAttributedString(
          string: line + "\n",
          attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: heading ? .semibold : .regular),
            .foregroundColor: color,
          ]))
    }
    text.textStorage?.setAttributedString(styled)
    text.scrollToBeginningOfDocument(nil)
  }
}

struct RecentMerges: View {
  private func statusColor(_ note: String) -> Color {
    switch note {
    case "Synced": return .green
    case "No remote configured", "No origin remote configured": return .red
    default: return .orange
    }
  }

  @ObservedObject var box: Inbox
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Label("Recently merged · main", systemImage: "arrow.triangle.merge").font(.headline)
      Text(
        "Sync pulls incoming commits or tests and pushes all local commits when only one side changed."
      ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      ScrollView {
        VStack(spacing: 6) {
          ForEach(box.recentMerges, id: \.self) { name in
            HStack {
              VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: box.label(name)).lineLimit(1).truncationMode(.middle).help(
                  name.url.path)
                if let note = box.syncFeedback[name] {
                  Label(
                    note,
                    systemImage: note == "Synced"
                      ? "checkmark.circle.fill" : "exclamationmark.triangle"
                  )
                  .font(.caption).foregroundStyle(statusColor(note))
                  .lineLimit(1).help(note)
                }
              }
              Spacer()
              Button("Sync") { box.startSync(name.name, root: name.root) }.buttonStyle(
                .borderedProminent
              )
              .accessibilityLabel("Sync main in " + box.label(name))
            }.frame(height: 38)
          }
        }
      }.frame(height: CGFloat(min(3, box.recentMerges.count)) * 44)
    }.padding(10).background(Color.teal.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
  }
}

private func shellPath(_ path: String) -> String {
  "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
}

struct Tray: View {
  @ObservedObject var box: Inbox
  var expanded = false
  var body: some View {
    if box.settingUp {
      if expanded {
        ScrollView { Setup(box: box, draft: box.setupDraft) }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        Setup(box: box, draft: box.setupDraft)
      }
    } else {
      inboxBody.environment(\.expandedInbox, expanded)
    }
  }
  var inboxBody: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Image(systemName: "tray.full.fill").foregroundStyle(.teal)
        Text("Git Inbox").font(.title3.bold())
        Text("0.12").font(.caption).foregroundStyle(.secondary)
        Spacer()
        if box.busy {
          ProgressView().controlSize(.small)
        } else if box.selected != nil || box.batchReview != nil || box.threadItem != nil
          || box.showLog
        {
          Button("Back") { if box.threadDiff != nil { box.threadDiff = nil } else { box.reset() } }
        } else {
          Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(
              "Use Git Inbox for this task. Follow \(Inbox.helpers.appendingPathComponent("THREADS.md").path). For authorized commits use a dedicated branch, or a separate clone and a bundle if the original Git metadata is read-only. Send one review for related repositories and notify me there if you need input or access. Leave merges, deletion and publishing for my separate approval.",
              forType: .string)
            box.notice = "Copied Git Inbox instructions to paste into a thread."
          } label: {
            Image(systemName: "doc.on.doc")
          }.help("Copy thread instructions").accessibilityLabel("Copy thread instructions")
          Button {
            box.reset()
            box.setupDraft = SetupDraft()
            box.settingUp = true
          } label: {
            Image(systemName: "gearshape")
          }.help("Settings").accessibilityLabel("Settings")
          Button {
            box.showLog = true
          } label: {
            Image(systemName: "clock")
          }.help("Recent decisions")
          Button {
            box.refresh()
          } label: {
            Image(systemName: "arrow.clockwise")
          }.help("Check now")
        }
        if expanded {
          Button { ReviewWindow.close() } label: {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
          }.help("Close window and keep Git Inbox running").accessibilityLabel("Close window")
            .keyboardShortcut("w")
        } else {
          Button { ReviewWindow.show(box) } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
          }.help("Open in a larger window").accessibilityLabel("Open in a larger window")
        }
      }
      Divider()
      if box.atHome { InboxTabs(box: box) }
      if !box.warning.isEmpty { Text(box.warning).foregroundStyle(.orange) }
      if !box.error.isEmpty {
        ScrollView {
          Text(box.error).textSelection(.enabled).foregroundStyle(.red).frame(
            maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 95)
      }
      if !box.notice.isEmpty {
        Label(
          box.notice,
          systemImage: box.notice.hasPrefix("Dry run failed") || box.notice.contains("interrupted")
            || box.notice.contains("paused")
            ? "exclamationmark.triangle" : "checkmark.circle.fill"
        ).foregroundStyle(.primary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
      if let item = box.threadItem {
        ThreadPanel(box: box, item: item)
      } else if let group = box.activeGroup {
        Text(group.heading + " · " + group.project).font(.headline)
        Text(box.groupProgress).monospacedDigit()
        Button(box.stopGroup ? "Stopping…" : "Stop after this repository") { box.stopGroup = true }
          .disabled(box.stopGroup)
      } else if let review = box.batchReview {
        BatchPanel(box: box, plan: review)
      } else if let ticket = box.selected {
        detail(ticket)
      } else if box.showLog {
        Text("Recent decisions").font(.headline)
        if box.history.isEmpty { Text("No decisions yet.").foregroundStyle(.secondary) }
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            ForEach(box.history.prefix(30), id: \.id) { item in
              Text(item.result)
              Text(item.date, style: .relative).font(.caption).foregroundStyle(.secondary)
              Divider()
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.reviewHeight(245)
      } else if box.showingAttention {
        if box.alerts.isEmpty {
          Text("No threads need attention.").foregroundStyle(.secondary).padding(.vertical, 18)
        } else {
          Text("Acknowledge to clear a notice. Reply or grant access in the original thread.").font(
            .callout
          ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          ScrollView {
            LazyVStack(spacing: 10) {
              ForEach(box.alerts) { item in ThreadRow(box: box, item: item) }
            }
          }.reviewHeight(min(330, CGFloat(box.alerts.count) * 145))
        }
      } else if box.gitCount == 0 {
        if box.recentMerges.isEmpty {
          VStack(spacing: 8) {
            Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(.teal)
            Text("No requests waiting").font(.headline)
            Text("New proposals appear here automatically.").foregroundStyle(.secondary)
            Button("Copy fetch request") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(
                "python3 -B " + shellPath(Inbox.helpers.appendingPathComponent("request.py").path)
                  + " fetch .",
                forType: .string)
            }
          }.padding(.vertical, 18).frame(maxWidth: .infinity)
        }
      } else {
        ForEach(box.groups) { group in
          HStack {
            VStack(alignment: .leading, spacing: 3) {
              Text(box.label(group.project, in: group.url) + " · " + group.heading).font(.headline)
              Text("\(group.completed) of \(group.ids.count) complete").font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Review all \(group.count)…") { box.startGroup(group) }.buttonStyle(
              .borderedProminent)
          }.padding(10).background(Color.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        }
        Text("Review only repositories you trust. Git can run repository-configured helpers.").font(
          .callout
        ).foregroundStyle(.secondary)
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(box.requests) { item in ThreadRow(box: box, item: item) }
            ForEach(box.pending) { ticket in
              title(ticket)
              if box.isShared(ticket.url) {
                Label("Shared inbox", systemImage: "tray.2").font(.caption).foregroundStyle(
                  .secondary)
              }
              HStack {
                Button("Dismiss") { box.finish(ticket, "Dismissed") }
                Spacer()
                Button("Review…") { box.run(ticket) }
                if [.sync, .pull, .fetch].contains(ticket.proposal.action) {
                  Button(
                    ticket.proposal.action == .sync
                      ? "Sync" : ticket.proposal.action == .pull ? "Pull only" : "Fetch"
                  ) {
                    box.run(ticket, sync: true)
                  }.buttonStyle(.borderedProminent)
                }
              }
              Divider()
            }
          }
        }.reviewHeight(
          min(
            box.recentMerges.isEmpty ? 350 : 215,
            CGFloat(box.pending.count) * 132 + CGFloat(box.requests.count) * 190))
      }
      if box.busy {
        ActivityPanel(activity: box.activity).id(ObjectIdentifier(box.activity))
      }
      if box.atHome && !box.showingAttention && !box.recentMerges.isEmpty {
        RecentMerges(box: box)
      }
      if expanded { Spacer(minLength: 0).layoutPriority(-1) }
      Divider()
      HStack {
        Label("User approval", systemImage: "hand.raised").font(.caption).foregroundStyle(
          .secondary)
        Spacer()
        if !box.busy && box.activity.hasOutput {
          LastOutput(activity: box.activity)
        }
        if box.atHome {
          if box.folders.count > 1 {
            Menu("Sync a repository…") {
              ForEach(box.folders, id: \.root) { folder in
                Button(folder.root.path) { box.chooseRepo(in: folder) }
              }
            }.fixedSize().disabled(box.busy)
          } else {
            Button("Sync a repository…") { box.chooseRepo(in: box.folders[0]) }.disabled(box.busy)
          }
        }
        Button("Quit") { NSApp.terminate(nil) }.disabled(box.busy)
      }
    }.padding(16).frame(
      width: expanded ? nil : box.selected == nil && box.batchReview == nil && box.activeGroup == nil
        && box.threadItem == nil ? 420 : 640
    ).frame(maxWidth: expanded ? .infinity : nil, maxHeight: expanded ? .infinity : nil,
      alignment: .topLeading).onAppear { box.refresh() }
  }
  @ViewBuilder func title(_ ticket: Ticket) -> some View {
    let p = ticket.proposal
    VStack(alignment: .leading, spacing: 5) {
      Text(verbatim: box.label(p.repo, in: ticket.url)).font(.headline).textSelection(.enabled)
      HStack {
        Label(
          p.action == .commit
            ? "Commit · \(p.files.count) \(p.files.count == 1 ? "file" : "files")"
            : p.action.title, systemImage: p.action.icon)
        Text(verbatim: p.branch).font(.system(.callout, design: .monospaced))
        Text(p.head.isEmpty ? "First commit" : String((p.candidate ?? p.head).prefix(10)))
          .foregroundStyle(
            .secondary)
      }.foregroundStyle(.secondary)
      if p.action == .commit { Text(verbatim: p.message).lineLimit(2) }
    }
  }
  @ViewBuilder func detail(_ ticket: Ticket) -> some View {
    let p = ticket.proposal
    title(ticket)
    if let review = box.review {
      if p.action != .commit {
        Text(verbatim: "\(review.target) → \(p.branch)").font(
          .system(.callout, design: .monospaced)
        ).textSelection(.enabled)
        if [.sync, .pull, .fetch].contains(p.action) {
          Label(
            p.action == .sync
              ? "Sync can fast-forward or dry-run and publish local commits. Use Fetch step by step to approve each change."
              : p.action == .pull
                ? "Fetch and fast-forward a clean checkout only. Nothing will be pushed."
                : "Refresh the remote branch information. Your checkout and index stay unchanged.",
            systemImage: "arrow.down.circle"
          ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if review.plan == .reconcile {
          Label(
            "Advance the local branch and carry over staged and unstaged edits separately. No commits or pushes.",
            systemImage: "arrow.triangle.merge"
          ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if p.action == .merge {
          Label(
            review.plan == .isolate || review.plan == .reuse
              ? "Keep local edits in place. Review the combined commits on a separate branch."
              : "Update the clean working copy. Nothing will be published.",
            systemImage: "arrow.triangle.merge"
          ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if p.action.isTest {
          Label(
            "Dry run only. Git will contact GitHub over SSH and check the branch before and after. Nothing will be published.",
            systemImage: "checkmark.shield"
          ).foregroundStyle(.teal).fixedSize(horizontal: false, vertical: true)
        } else {
          Text(
            "This publishes the reviewed commits to GitHub. Git Inbox will check the remote before and after."
          )
          .foregroundStyle(.secondary)
        }
      }
      DiffView(
        value: (p.action == .commit ? p.message + "\n\n" : "") + review.summary + "\n"
          + review.detail
      )
      .reviewHeight(320).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(
        RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
      HStack {
        Button("Dismiss") { box.finish(ticket, "Dismissed") }
        Spacer()
        if p.action == .sync {
          Button("Sync") { box.run(ticket, approved: review, sync: true) }.buttonStyle(
            .borderedProminent)
        }
        Button(p.action.button(review.plan)) {
          box.run(ticket, approved: review)
        }.buttonStyle(.borderedProminent).tint(
          p.action == .commit ? Color(red: 0.01, green: 0.44, blue: 0.43) : .indigo)
      }
    } else if box.busy {
      if !box.syncProgress.isEmpty {
        Text(verbatim: box.syncProgress).foregroundStyle(.secondary)
      }
    } else {
      HStack {
        Button("Dismiss") { box.finish(ticket, "Dismissed") }
        Spacer()
        Button("Review again") { box.run(ticket) }
      }
    }
  }
}

#if !UI_TEST
  @MainActor final class InboxDelegate: NSObject, NSApplicationDelegate {
    static let inbox = Inbox()
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
      ReviewWindow.show(Self.inbox)
      return false
    }
  }

  @main struct GitInboxApp: App {
    @NSApplicationDelegateAdaptor(InboxDelegate.self) private var delegate
    @ObservedObject private var inbox = InboxDelegate.inbox
    var body: some Scene {
      MenuBarExtra {
        Tray(box: inbox)
      } label: {
        if inbox.alerts.isEmpty && inbox.gitCount == 0 {
          Image(systemName: "tray")
        } else {
          Image(nsImage: TrayBadge.image(inbox.alerts.count, inbox.gitCount)).renderingMode(
            .original
          )
          .accessibilityLabel(
            "\(inbox.alerts.count) threads need attention, \(inbox.gitCount) Git requests")
        }
      }.menuBarExtraStyle(.window)
    }
  }
#endif
