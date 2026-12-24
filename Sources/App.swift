import AppKit
import SwiftUI

extension Action {
  var title: String {
    switch self {
    case .commit: return "Commit"
    case .fetch: return "Fetch from origin"
    case .sync: return "Sync · Fetch first"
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
    case .fetch, .sync: return "arrow.down.circle"
    case .merge: return "arrow.triangle.merge"
    case .dryRun, .testMerge: return "checkmark.shield"
    case .push, .publishMerge: return "arrow.up.circle"
    }
  }
  func button(_ plan: Review.Plan) -> String {
    switch self {
    case .commit: return "Approve local commit"
    case .fetch, .sync: return "Fetch from GitHub"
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
  @Published var history: [Receipt] = []
  @Published var selected: Ticket?
  @Published var review: Review?
  @Published var busy = false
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
  static let sharedDirectory = URL(fileURLWithPath: "/tmp", isDirectory: true)
    .resolvingSymlinksInPath()
    .appendingPathComponent("git-inbox-" + NSUserName(), isDirectory: true)
  let queue: URL
  let shared: URL?
  init(queue: URL? = nil, shared: URL? = nil) {
    self.queue = queue ?? Repository.root.appendingPathComponent("tmp/git-inbox")
    self.shared = shared ?? (queue == nil ? Self.sharedDirectory : nil)
    refresh()
    timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
  }
  func checkDirectory(_ dir: URL, create: Bool = false) throws {
    guard dir.path == queue.path || dir.path == shared?.path,
      dir.resolvingSymlinksInPath().path == dir.path
    else {
      throw Issue("An inbox path is outside the allowed locations or is a symbolic link.")
    }
    let fm = FileManager.default
    if create && !fm.fileExists(atPath: dir.path) {
      try fm.createDirectory(
        at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    if dir.path == shared?.path && fm.fileExists(atPath: dir.path) {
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
    guard !busy else { return }
    let fm = FileManager.default
    var tickets = [Ticket]()
    var results = [Receipt]()
    var invalid = 0
    var issues = [String]()
    var foundGroups = [PushGroup]()
    var messages = [ThreadItem]()
    for queue in [self.queue, shared].compactMap({ $0 }) {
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
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data), receipt.id == t.id
            {
              results.append(receipt)
            } else {
              tickets.append(t)
            }
          }
          for f in files where f.pathExtension == "gitbatch" {
            do {
              let manifest = queue.appendingPathComponent(f.lastPathComponent, isDirectory: false)
              if let group = try PushGroup.resolve(
                manifest, all: all, results: Array(results.dropFirst(firstResult)))
              {
                foundGroups.append(group)
              }
            } catch { issues.append(error.localizedDescription) }
          }
        }
      } catch { issues.append(error.localizedDescription) }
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
      error = "This review was replaced or closed."
    }
    history = results.sorted { $0.date > $1.date }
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
    notice = text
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

  func chooseRepo() {
    let panel = NSOpenPanel()
    panel.directoryURL = Repository.root
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Queue sync"
    panel.message =
      "Choose a trusted Git repository under ~/ai-repos. You’ll review each step before it runs."
    NSApp.activate(ignoringOtherApps: true)
    panel.begin { [weak self] response in
      guard response == .OK, let url = panel.url?.resolvingSymlinksInPath(), let self else {
        return
      }
      do {
        let prefix = Repository.root.path + "/"
        guard url.path.hasPrefix(prefix),
          FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path)
        else {
          throw Issue("Choose a repository root inside ~/ai-repos.")
        }
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = ["--no-optional-locks", "-C", url.path, "log", "-1", "--format=%H"]
        task.standardOutput = output
        task.standardInput = FileHandle.nullDevice
        try task.run()
        let head = String(
          decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
          throw Issue("Choose a branch with at least one commit.")
        }
        let probe = Proposal(
          repo: String(url.path.dropFirst(prefix.count)), branch: "main", head: head, message: "",
          action: .sync, files: [])
        let ref = try Repository(probe).git(["symbolic-ref", "HEAD"]).trimmingCharacters(
          in: .whitespacesAndNewlines)
        guard ref.hasPrefix("refs/heads/") else { throw Issue("Select a local branch first.") }
        self.reset()
        try self.enqueue(
          Proposal(
            repo: probe.repo, branch: String(ref.dropFirst(11)), head: head, message: "",
            action: .sync, files: []))
      } catch { self.error = error.localizedDescription }
    }
  }
  func run(_ t: Ticket, approved: Review? = nil) {
    guard !busy else { return }
    busy = true
    error = ""
    notice = ""
    selected = t
    review = nil
    Task {
      do {
        try checkDirectory(t.url.deletingLastPathComponent())
        let result: (Review?, String?, Proposal?) = try await Task.detached(
          priority: .userInitiated
        ) {
          guard t.url.resolvingSymlinksInPath().path == t.url.path,
            try Ticket.read(t.url) == t
          else { throw Issue("Request changed. Review again.") }
          let repo = try Repository(t.proposal)
          if let approved {
            let status = try repo.approve(approved)
            do { return (nil, status, try repo.next(after: approved, result: status)) } catch {
              return (nil, status + ". Follow-up paused. " + error.localizedDescription, nil)
            }
          }
          return (try repo.review(), nil, nil)
        }.value
        busy = false
        if let status = result.1 {
          finish(t, status)
          if let next = result.2 {
            do { try enqueue(next, in: t.url.deletingLastPathComponent()) } catch {
              self.error =
                "Step completed. Could not queue the next review. " + error.localizedDescription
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
        self.error = error.localizedDescription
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

struct Tray: View {
  @ObservedObject var box: Inbox
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Image(systemName: "tray.full.fill").foregroundStyle(.teal)
        Text("Git Inbox").font(.title3.bold())
        Text("0.7").font(.caption).foregroundStyle(.secondary)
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
              "Use Git Inbox for this task. Follow ~/ai-repos/my-helpers/git-inbox/THREADS.md. For authorized commits use a dedicated branch, or a separate clone and a bundle if the original Git metadata is read-only. Send one review for related repositories and notify me there if you need input or access. Leave merges, deletion and publishing for my separate approval.",
              forType: .string)
            box.notice = "Copied Git Inbox instructions to paste into a thread."
          } label: {
            Image(systemName: "doc.on.doc")
          }.help("Copy thread instructions").accessibilityLabel("Copy thread instructions")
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
          systemImage: box.notice.hasPrefix("Dry run failed")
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
        }.frame(height: 245)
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
          }.frame(height: min(330, CGFloat(box.alerts.count) * 145))
        }
      } else if box.gitCount == 0 {
        VStack(spacing: 8) {
          Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(.teal)
          Text("No requests waiting").font(.headline)
          Text("New proposals appear here automatically.").foregroundStyle(.secondary)
          Button("Copy example command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(
              "~/ai-repos/my-helpers/git-inbox/request.py commit ~/ai-repos/my-helpers/skyscene --all -m 'Initial SkyScene prototype'",
              forType: .string)
          }
        }.padding(.vertical, 18).frame(maxWidth: .infinity)
      } else {
        ForEach(box.groups) { group in
          HStack {
            VStack(alignment: .leading, spacing: 3) {
              Text(group.project + " · " + group.heading).font(.headline)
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
              title(ticket.proposal)
              if ticket.url.deletingLastPathComponent().path == box.shared?.path {
                Label("Shared inbox", systemImage: "tray.2").font(.caption).foregroundStyle(
                  .secondary)
              }
              HStack {
                Button("Dismiss") { box.finish(ticket, "Dismissed") }
                Spacer()
                Button("Review…") { box.run(ticket) }.buttonStyle(.borderedProminent)
              }
              Divider()
            }
          }
        }.frame(
          height: min(350, CGFloat(box.pending.count) * 132 + CGFloat(box.requests.count) * 190))
      }
      Divider()
      HStack {
        Label("Manual approval", systemImage: "hand.raised").font(.caption).foregroundStyle(
          .secondary)
        Spacer()
        if box.atHome {
          Button("Sync a repository…") { box.chooseRepo() }.disabled(box.busy)
        }
        Button("Quit") { NSApp.terminate(nil) }.disabled(box.busy)
      }
    }.padding(16).frame(
      width: box.selected == nil && box.batchReview == nil && box.activeGroup == nil
        && box.threadItem == nil ? 420 : 640
    ).onAppear { box.refresh() }
  }
  @ViewBuilder func title(_ p: Proposal) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(verbatim: p.repo).font(.headline).textSelection(.enabled)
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
    title(p)
    if let review = box.review {
      if p.action != .commit {
        Text(verbatim: "\(review.target) → \(p.branch)").font(
          .system(.callout, design: .monospaced)
        ).textSelection(.enabled)
        if p.action == .sync || p.action == .fetch {
          Label(
            "Refresh the remote branch information. Your checkout and index stay unchanged.",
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
      .frame(height: 320).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(
        RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
      HStack {
        Button("Dismiss") { box.finish(ticket, "Dismissed") }
        Spacer()
        Button(p.action.button(review.plan)) {
          box.run(ticket, approved: review)
        }.buttonStyle(.borderedProminent).tint(
          p.action == .commit ? Color(red: 0.01, green: 0.44, blue: 0.43) : .indigo)
      }
    } else if box.busy {
      Text("Working with Git…").foregroundStyle(.secondary)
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
  @main struct GitInboxApp: App {
    @StateObject private var inbox = Inbox()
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
