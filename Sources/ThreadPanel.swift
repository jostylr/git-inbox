import AppKit
import SwiftUI

extension Inbox {
  var gitCount: Int { pending.count + requests.count }
  var showingAttention: Bool { attentionTab ?? !alerts.isEmpty }
  var atHome: Bool {
    selected == nil && batchReview == nil && activeGroup == nil && threadItem == nil && !showLog
  }
  func selectTab(_ attention: Bool) {
    reset()
    attentionTab = attention
  }
  func validateThread(_ item: ThreadItem) throws {
    try checkDirectory(item.url.deletingLastPathComponent())
    guard try ThreadItem.read(item.url) == item, try item.finished() == nil else {
      throw Issue("The thread request changed or closed.")
    }
  }
  func closeThread(_ item: ThreadItem) {
    guard !busy else { return }
    do {
      let lock = try item.lockDecision()
      defer { try? lock.close() }
      try validateThread(item)
      try item.respond(item.message.kind == .notify ? "Acknowledged" : "Declined")
      reset()
    } catch { self.error = error.localizedDescription }
    refresh()
  }
  func openThread(
    _ item: ThreadItem, approval: MergePlan? = nil, saveOnly: Bool = false, reconcile: Bool = false
  ) {
    guard !busy, item.message.kind != .notify,
      approval == nil || (approval == mergePlan && approval?.item == item)
    else { return }
    let remove = deleteSources
    reset()
    threadItem = item
    busy = true
    threadProgress =
      approval == nil ? "Checking branches and preparing diffs…" : "Rechecking all repositories…"
    Task {
      defer {
        busy = false
        refresh()
      }
      do {
        let lock = try approval == nil ? nil : item.lockDecision()
        defer { try? lock?.close() }
        try validateThread(item)
        let root = try folder(for: item.url.deletingLastPathComponent()).root
        let result: (MergePlan?, String?) = try await activity.perform {
          let service = LocalMerge(root: root)
          if let approval {
            if saveOnly { return (nil, try service.saveBranch(approval)) }
            let text = try service.apply(approval, deleteBranches: remove, reconcile: reconcile) {
              text in
              Task { @MainActor in
                if self.busy && self.threadItem == item { self.threadProgress = text }
              }
            }
            return (nil, text)
          }
          return (try service.plan(item), nil)
        }
        if let status = result.1 {
          reset()
          notice = status
          if !saveOnly {
            for member in item.message.members {
              if let location = try? RepoLocation.resolve(member.repo, from: root) {
                syncFeedback[location] = nil
              }
            }
          }
          do {
            try self.checkDirectory(item.url.deletingLastPathComponent())
            try item.respond(status)
          } catch {
            self.error =
              "Operation completed but the receipt could not be written. Check the repository before retrying."
          }
        } else {
          mergePlan = result.0
        }
      } catch { self.error = error.localizedDescription }
    }
  }
  func showCommit(_ b: BranchPlan, _ c: Change) {
    guard !busy, let item = threadItem else { return }
    error = ""
    busy = true
    threadProgress = "Loading commit…"
    Task {
      defer {
        busy = false
        refresh()
      }
      do {
        try validateThread(item)
        let root = try folder(for: item.url.deletingLastPathComponent()).root
        let patch = try await activity.perform { try LocalMerge(root: root).commitDiff(b, c) }
        diffTitle = c.short + " · " + c.subject
        threadDiff = patch
      } catch { self.error = error.localizedDescription }
    }
  }
}

struct InboxTabs: View {
  @ObservedObject var box: Inbox
  var body: some View {
    HStack(spacing: 6) {
      tab(true, "Needs attention", box.alerts.count, .red, "exclamationmark.bubble.fill")
      tab(
        false, "Git requests", box.gitCount, Color(red: 0.91, green: 0.68, blue: 0.03),
        "arrow.triangle.branch")
    }
  }
  func tab(_ attention: Bool, _ title: String, _ number: Int, _ tint: Color, _ symbol: String)
    -> some View
  {
    Button {
      box.selectTab(attention)
    } label: {
      HStack {
        Image(systemName: symbol).foregroundStyle(tint)
        Text(title).font(.callout.weight(.medium))
        Spacer()
        Text(String(number)).font(.callout.monospacedDigit().bold()).foregroundStyle(Color.primary)
          .padding(.horizontal, 6).padding(.vertical, 2).background(
            tint.opacity(0.19), in: Capsule())
      }.padding(.horizontal, 9).frame(height: 36)
        .background(
          box.showingAttention == attention ? tint.opacity(0.10) : Color.clear,
          in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 8).stroke(
            tint.opacity(box.showingAttention == attention ? 0.60 : 0.15))
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

extension ThreadRequest {
  var localDate: String {
    guard let stamp = ISO8601DateFormatter().date(from: date) else { return date }
    return stamp.formatted(date: .abbreviated, time: .shortened)
  }
}

struct ThreadRow: View {
  @ObservedObject var box: Inbox
  let item: ThreadItem
  var body: some View {
    let q = item.message
    let alert = q.kind == .notify
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Image(
          systemName: alert
            ? (q.title == "access" ? "lock.fill" : "questionmark.bubble.fill")
            : "arrow.triangle.branch"
        ).foregroundStyle(alert ? Color.red : Color.teal)
        Text(verbatim: alert ? q.thread : q.title).font(.headline).textSelection(.enabled)
        Spacer()
      }
      if alert {
        Text(verbatim: q.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      } else {
        Text(verbatim: q.thread + " · " + (box.label(q.members.last?.repo ?? "", in: item.url)))
          .foregroundStyle(.secondary)
        if q.members.count > 1 {
          Text(
            verbatim: "Includes "
              + q.members.dropLast().map { box.label($0.repo, in: item.url) }.joined(
                separator: ", ")
          )
          .font(.caption).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        if let old = q.supersedes {
          Label("Replaces review " + old.prefix(8), systemImage: "arrow.triangle.2.circlepath")
            .font(.caption.bold()).foregroundStyle(.teal).help(old)
        }
        Text(verbatim: q.text).lineLimit(2)
      }
      HStack {
        Text(
          alert
            ? (q.title == "access" ? "Access requested" : "Input requested")
            : (q.members.count == 1
              ? (q.kind == .bundle ? "Bundle · " : "") + q.members[0].branch + " → main"
              : "\(q.members.count) repositories → main")
        ).font(.callout).lineLimit(1)
        Spacer()
        if alert {
          Button("Acknowledge") { box.closeThread(item) }
        } else {
          Button(q.kind == .bundle ? "Review bundle…" : "Review branches…") { box.openThread(item) }
            .buttonStyle(.borderedProminent)
        }
      }
      Text(
        verbatim: (box.isShared(item.url)
          ? "Shared inbox · " : "") + q.localDate + " · "
          + String(item.url.deletingPathExtension().lastPathComponent.prefix(8))
      ).font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
      .background(
        (alert ? Color.red : Color.teal).opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
  }
}

struct ThreadPanel: View {
  @Environment(\.expandedInbox) var expanded
  @ObservedObject var box: Inbox
  let item: ThreadItem
  var body: some View {
    let q = item.message
    VStack(alignment: .leading, spacing: 10) {
      Text(verbatim: q.title).font(.title3.bold()).lineLimit(2).textSelection(.enabled)
      Text(verbatim: q.thread + "  ·  " + q.localDate).font(.callout).foregroundStyle(.secondary)
        .lineLimit(2)
      if let old = q.supersedes {
        Text("Replaces review " + old).font(.caption).textSelection(.enabled)
      }
      if box.busy {
        Text(verbatim: box.threadProgress).padding(.vertical, 12)
      } else if let diff = box.threadDiff {
        HStack {
          Image(systemName: "doc.text").foregroundStyle(.secondary)
          Text(verbatim: box.diffTitle).font(.headline).lineLimit(1).truncationMode(.middle)
        }
        DiffView(value: diff).reviewHeight(362)
      } else if let plan = box.mergePlan {
        HStack {
          Text(
            "\(plan.branches.count) \(plan.branches.count == 1 ? "repo" : "repos") · \(plan.count) \(plan.count == 1 ? "commit" : "commits")"
          ).font(.callout.bold())
          Spacer()
          Button("Preview HISTORY.md") {
            box.diffTitle = plan.primary.id + "/HISTORY.md · append"
            box.threadDiff = plan.history
          }
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: q.text).fixedSize(horizontal: false, vertical: true).textSelection(
              .enabled
            ).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(plan.branches) { b in
              branch(b, plan: plan)
            }
          }.padding(.trailing, 6)
        }.reviewHeight(plan.matching == nil ? 285 : 218)
        if let match = plan.matching {
          VStack(alignment: .leading, spacing: 5) {
            HStack {
              Label(
                "\(match.fileCount) files match commit \(match.short)",
                systemImage: "checkmark.shield.fill"
              ).font(.headline).foregroundStyle(.teal)
              Spacer()
              Button("Remaining changes") {
                box.diffTitle = "From local files to the submitted tip"
                box.threadDiff =
                  match.remaining.isEmpty
                  ? "All submitted files already match. Only the history entry remains."
                  : match.remaining
              }
            }
            if !match.gitlinks.isEmpty {
              Text("Clean submodules left unchanged · " + match.gitlinks.keys.sorted().joined(separator: ", "))
                .font(.callout).lineLimit(2).truncationMode(.middle)
            }
            Text(
              "Git Inbox will back up the matching files and index before applying the remaining changes."
            ).font(.callout).fixedSize(horizontal: false, vertical: true)
          }.padding(10).background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
        }
        Label(
          "Merge locally into main and append HISTORY.md in " + plan.primary.id + ". No push.",
          systemImage: "doc.badge.plus"
        ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if plan.branches.count == 1 && plan.primary.spec.bundle != nil {
          Text(
            "Save as local branch creates " + plan.primary.spec.importName
              + " and leaves main, files and staging untouched."
          ).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if plan.branches.count > 1 {
          Text(
            "Components merge first. If a later merge fails, earlier merges remain and all branches are kept."
          ).font(.caption).foregroundStyle(.secondary)
        }
        HStack {
          Button("Decline") { box.closeThread(item) }
          Spacer()
          let n = plan.branches.filter { $0.canRemove }.count
          if plan.branches.count == 1 && plan.primary.spec.bundle != nil {
            Button("Save as local branch") { box.openThread(item, approval: plan, saveOnly: true) }
          }
          if n > 0 {
            Toggle("Delete merged local branches (\(n))", isOn: $box.deleteSources).toggleStyle(
              .checkbox)
          }
          if plan.matching != nil {
            Button("Merge and reconcile matching local edits") {
              box.openThread(item, approval: plan, reconcile: true)
            }.buttonStyle(.borderedProminent).tint(.teal)
          } else {
            Button(plan.branches.count > 1 ? "Merge all into main" : "Merge into main") {
              box.openThread(item, approval: plan)
            }.buttonStyle(.borderedProminent).tint(.teal)
          }
        }
      } else {
        ScrollView {
          Text(verbatim: q.text).textSelection(.enabled).frame(
            maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: expanded ? .infinity : 160)
        HStack {
          Button("Decline") { box.closeThread(item) }
          Spacer()
          Button("Review again") { box.openThread(item) }
        }
      }
    }
  }

  func branch(_ b: BranchPlan, plan: MergePlan) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(verbatim: box.label(b.id, in: item.url)).font(.headline).textSelection(.enabled)
        if plan.primary.id == b.id { Text("PRIMARY").font(.caption2.bold()).foregroundStyle(.teal) }
        Spacer()
        if !b.diff.isEmpty {
          Button("Files changed") {
            box.diffTitle = b.id + " · changes to main"
            box.threadDiff = b.diff
          }
        }
      }
      Text(
        verbatim: (b.spec.recordOnly
          ? "main · history and pointers"
          : (b.spec.bundle == nil ? "" : "bundle/") + b.spec.branch + " → main")
          + " · " + String(b.spec.base.prefix(10))
      ).font(.caption.monospaced()).foregroundStyle(.secondary)
      if b.checkout != "refs/heads/main" {
        Text("Switch this checkout to main before merging").font(.caption).foregroundStyle(
          .secondary)
      }
      if let digest = b.spec.bundle {
        Text("Git bundle · SHA-256 " + String(digest.prefix(12)) + " · Source clone unchanged")
          .font(.caption).foregroundStyle(.teal)
      } else if !b.canRemove && !b.spec.recordOnly {
        Text("Keep branch · protected or active in another worktree").font(.caption)
          .foregroundStyle(.orange)
      }
      ForEach(b.commits) { change in
        Button {
          box.showCommit(b, change)
        } label: {
          HStack {
            Text(verbatim: change.short).font(.caption.monospaced()).foregroundStyle(.teal)
            Text(verbatim: change.subject).lineLimit(2).multilineTextAlignment(.leading)
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
          }.padding(.vertical, 3).contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      if b.id == plan.primary.id {
        ForEach(plan.pins, id: \.path) { pin in
          let child = plan.branches[pin.index]
          Text(
            verbatim: pin.path + " · " + pin.previous.prefix(10) + " → "
              + (child.fastForward
                ? String(child.spec.head.prefix(10)) : "merge of " + child.spec.head.prefix(10))
          ).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
      }
    }.padding(10).background(Color.secondary.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
  }
}

// MenuBarExtra can simplify text styling. Bake both counters into one non-template image.
enum TrayBadge {
  static func image(_ attention: Int, _ git: Int) -> NSImage {
    func label(_ n: Int) -> String { n > 99 ? "99+" : String(n) }
    func width(_ n: Int) -> CGFloat { CGFloat(label(n).count * 7 + 9) }
    let left = width(attention)
    let right = width(git)
    let size = NSSize(width: left + right + 22, height: 18)
    let image = NSImage(size: size, flipped: false) { _ in
      func counter(_ x: CGFloat, _ w: CGFloat, _ n: Int, _ color: NSColor) {
        let rect = NSRect(x: x, y: 1, width: w, height: 16)
        (n == 0 ? NSColor(calibratedWhite: 0.83, alpha: 1) : color).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        let attrs: [NSAttributedString.Key: Any] = [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold),
          .foregroundColor: NSColor.black,
        ]
        let value = label(n) as NSString
        let s = value.size(withAttributes: attrs)
        value.draw(
          at: NSPoint(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2),
          withAttributes: attrs)
      }
      counter(0, left, attention, NSColor(calibratedRed: 1, green: 0.38, blue: 0.34, alpha: 1))
      counter(left + 22, right, git, NSColor(calibratedRed: 1, green: 0.83, blue: 0.14, alpha: 1))
      let icon = NSImage(systemSymbolName: "tray.fill", accessibilityDescription: nil)
      icon?.draw(in: NSRect(x: left + 3, y: 1, width: 16, height: 16))
      return true
    }
    image.isTemplate = false
    return image
  }
}
