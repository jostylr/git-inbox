import Foundation
import SwiftUI

// A manifest groups existing tickets. It never authorizes an operation.
struct BatchManifest: Codable {
  let ids: [String]
  static func read(_ url: URL) throws -> BatchManifest {
    let attrs = try url.resourceValues(forKeys: [
      .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
    ])
    guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
      attrs.isRegularFile == true, attrs.isSymbolicLink == false,
      (attrs.fileSize ?? Int.max) < 32768
    else { throw Issue("Invalid group file.") }
    let m = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    guard (2...64).contains(m.ids.count), Set(m.ids).count == m.ids.count else {
      throw Issue("Invalid group size.")
    }
    return m
  }
}

struct PushGroup: Identifiable, Equatable {
  let url: URL
  let ids: [String]
  let tickets: [Ticket]
  let live: Bool
  let project: String
  var id: String { url.path }
  var count: Int { tickets.count }
  var completed: Int { ids.count - count }
  var heading: String { live ? "Component pushes" : "Dry runs" }
  var button: String { live ? "Approve all \(count) pushes" : "Run all \(count) dry runs" }

  static func resolve(_ url: URL, all: [Ticket], results: [Receipt], directProject: String? = nil)
    throws -> PushGroup?
  {
    let m = try BatchManifest.read(url)
    let local = all.filter {
      $0.url.deletingLastPathComponent().path == url.deletingLastPathComponent().path
    }
    let byID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let status = Dictionary(
      results.map { ($0.id, $0.result) }, uniquingKeysWith: { first, _ in first })
    var dry = [Ticket]()
    var live = [Ticket]()
    var roots = Set<String>()
    var repos = Set<String>()
    var targets = Set<String>()
    var missingPush = false
    for id in m.ids {
      guard let t = byID[id] else { throw Issue("Missing or replaced batch ticket.") }
      let p = t.proposal
      let parts = p.repo.split(separator: "/")
      guard p.action == .dryRun, p.guided != true, p.candidate == nil,
        parts.count > 1 || directProject != nil, let base = p.expectedBase, base != p.head,
        let target = p.expectedTarget,
        targets.insert(target.lowercased()).inserted, repos.insert(p.repo.lowercased()).inserted
      else { throw Issue("Groups need distinct component dry runs with fixed destinations.") }
      roots.insert(directProject ?? String(parts[0]))
      if let result = status[id] {
        let suffix = " · " + p.repo + " / " + p.branch
        let expected =
          "Dry run passed. Would fast-forward to " + p.head.prefix(10) + ". Remote unchanged at "
          + base.prefix(10) + "." + suffix
        guard result == expected else { return nil }
        let push = Proposal(
          repo: p.repo, branch: p.branch, head: p.head, message: "", action: .push, files: [],
          guided: p.guided, expectedBase: base, expectedTarget: target)
        let matches = local.filter { $0.proposal == push }
        guard matches.count <= 1 else { throw Issue("Duplicate component push.") }
        if let next = matches.first {
          if let done = status[next.id] {
            guard done == "Pushed and verified " + p.head.prefix(10) + suffix else { return nil }
          } else {
            live.append(next)
          }
        } else {
          missingPush = true
        }
      } else {
        dry.append(t)
      }
    }
    guard roots.count == 1, let project = roots.first else {
      throw Issue("A group must share a project.")
    }
    let pending = dry.isEmpty ? live : dry
    guard !pending.isEmpty, !dry.isEmpty || !missingPush else { return nil }
    return PushGroup(
      url: url, ids: m.ids, tickets: pending.sorted { $0.proposal.repo < $1.proposal.repo },
      live: dry.isEmpty, project: project)
  }
}

struct BatchReview: Equatable {
  let group: PushGroup
  let previews: [Review]
}

extension Inbox {
  func checkBatchTicket(_ ticket: Ticket) throws {
    try checkDirectory(ticket.url.deletingLastPathComponent())
    guard ticket.url.resolvingSymlinksInPath().path == ticket.url.path,
      try Ticket.read(ticket.url) == ticket,
      !FileManager.default.fileExists(atPath: ticket.url.appendingPathExtension("result").path)
    else { throw Issue("A request changed or has already been processed.") }
  }

  func startGroup(_ group: PushGroup, approved: BatchReview? = nil) {
    guard !busy, groups.contains(group),
      approved == nil
        || (approved == batchReview && approved?.group == group
          && approved?.previews.count == group.count)
    else { return }
    reset()
    busy = true
    stopGroup = false
    activeGroup = group
    Task {
      var previews = [Review]()
      var done = 0
      var current = ""
      defer {
        busy = false
        activeGroup = nil
        groupProgress = ""
        refresh()
      }
      do {
        try checkDirectory(group.url.deletingLastPathComponent())
        guard try BatchManifest.read(group.url).ids == group.ids else {
          throw Issue("Group membership changed.")
        }
        let verb = approved == nil ? "Reviewing" : (group.live ? "Publishing" : "Testing")
        for (i, t) in group.tickets.enumerated() {
          current = t.proposal.repo
          if stopGroup { break }
          groupProgress = "\(verb) \(i+1) of \(group.count) · \(current)"
          try checkBatchTicket(t)
          guard try BatchManifest.read(group.url).ids == group.ids else {
            throw Issue("Group changed.")
          }
          let root = try folder(for: t.url.deletingLastPathComponent()).root
          let reviewed = approved?.previews[i]
          let result: (Review?, String?) = try await Task.detached(priority: .userInitiated) {
            let repo = try Repository(t.proposal, root: root)
            guard t.proposal.action == (group.live ? .push : .dryRun),
              let base = t.proposal.expectedBase, let target = t.proposal.expectedTarget
            else { throw Issue("Unexpected batch request.") }
            if let reviewed {
              guard reviewed.tree == base && reviewed.target == target else {
                throw Issue("Destination changed.")
              }
              return (nil, try repo.approve(reviewed))
            }
            let r = try repo.review()
            guard r.tree == base && r.target == target else {
              throw Issue("Review does not match the proposed destination.")
            }
            return (r, nil)
          }.value
          if let review = result.0 { previews.append(review) }
          if let text = result.1 {
            if !group.live
              && (!text.hasPrefix("Dry run passed. Would fast-forward")
                || text.contains("cached origin differs"))
            {
              throw Issue(text)
            }
            try checkBatchTicket(t)
            try saveReceipt(t, text + " · " + current + " / " + t.proposal.branch)
            done += 1
          }
        }
        if stopGroup && done < group.count {
          notice =
            approved == nil
            ? "Review canceled."
            : "Stopped after \(done) of \(group.count). Completed steps remain in history."
        } else if approved == nil {
          batchReview = BatchReview(group: group, previews: previews)
        } else {
          notice =
            group.live
            ? "Pushed and verified \(done) components."
            : "\(done) dry runs passed. Nothing was published."
        }
      } catch {
        self.error =
          "\(current) · \(error.localizedDescription)\nStopped after \(done) completed actions."
          + (approved != nil && group.live ? " Check the remote before retrying." : "")
      }
    }
  }
}

struct BatchPanel: View {
  @ObservedObject var box: Inbox
  let plan: BatchReview
  var body: some View {
    let group = plan.group
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(group.heading + " · " + box.label(group.project, in: group.url)).font(.title3.bold())
        Spacer()
        Text("\(group.count) repositories").foregroundStyle(.secondary)
      }
      Label(
        group.live
          ? "Publish these commits to GitHub in sequence. Completed pushes cannot be rolled back here."
          : "Test each push over SSH. Nothing will be published.",
        systemImage: group.live ? "arrow.up.circle" : "checkmark.shield"
      )
      .foregroundStyle(group.live ? Color.orange : Color.teal).fixedSize(
        horizontal: false, vertical: true)
      if let i = box.groupSelection {
        Button("All repositories") { box.groupSelection = nil }
        Text(verbatim: plan.previews[i].target).font(.callout.monospaced())
        DiffView(value: plan.previews[i].summary + "\n" + plan.previews[i].detail).frame(
          height: 260)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(group.tickets.indices, id: \.self) { i in
              let p = group.tickets[i].proposal
              let r = plan.previews[i]
              HStack {
                VStack(alignment: .leading, spacing: 3) {
                  Text(verbatim: box.label(p.repo, in: plan.group.url)).font(.headline)
                  Text(
                    verbatim: r.target.replacingOccurrences(of: "git@github.com:", with: "") + " · "
                      + p.branch
                  ).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                Text(verbatim: String(r.tree.prefix(8)) + " → " + String(p.head.prefix(8))).font(
                  .caption.monospaced())
                Button("Diff") { box.groupSelection = i }
              }
              Divider()
            }
          }.padding(.trailing, 6)
        }.frame(height: min(335, CGFloat(group.count) * 61))
        HStack {
          Text("Stops on the first error.").foregroundStyle(.secondary)
          Spacer()
          Button(group.button) { box.startGroup(group, approved: plan) }.buttonStyle(
            .borderedProminent
          ).tint(group.live ? .indigo : .teal)
        }
      }
    }
  }
}
