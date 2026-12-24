import AppKit
import SwiftUI

extension Inbox {
  static var helpers: URL {
    Bundle.main.resourceURL!.appendingPathComponent("Helpers")
  }
  static func installGuidance() throws {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [
      "-I", "-B", helpers.appendingPathComponent("Install-Git-Inbox.command").path,
    ]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw Issue(String(decoding: data.prefix(2048), as: UTF8.self))
    }
  }
  func configure(_ workspace: Workspace, install: Bool) {
    guard !busy else { return }
    do {
      try workspace.save()
      Workspace.current = workspace
      folders = InboxFolder.configured()
      syncFeedback.removeAll()
      reset()
      attentionTab = nil
      if install {
        do { try Self.installGuidance() } catch {
          self.error =
            "Settings saved. Could not install Codex guidance. " + error.localizedDescription
          return
        }
      }
      settingUp = false
      refresh()
      notice = install ? "Settings saved and Codex guidance verified." : "Settings saved."
    } catch { self.error = error.localizedDescription }
  }
}

final class SetupDraft: ObservableObject {
  @Published var roots =
    Workspace.current?.roots
    ?? (FileManager.default.fileExists(atPath: Workspace.legacy) ? [Workspace.legacy] : [])
  func add(_ urls: [URL]) {
    for url in urls {
      let path = url.resolvingSymlinksInPath().path
      if !roots.contains(path) { roots.append(path) }
    }
  }
  @Published var owners = Workspace.current?.owners.joined(separator: ", ") ?? ""
  @Published var install = false
}
struct Setup: View {
  @ObservedObject var box: Inbox
  @ObservedObject var draft: SetupDraft
  private var first: Bool { Workspace.current == nil }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Label(first ? "Welcome to Git Inbox" : "Git Inbox settings", systemImage: "tray.full.fill")
        .font(.title2.bold()).foregroundStyle(.teal)
      Text(
        "Review local Git requests in your menu bar. Only choose folders and repositories you trust."
      ).fixedSize(horizontal: false, vertical: true)
      Divider()
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("Repository folders").font(.headline)
          Spacer()
          Button("Add folders…") {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            panel.prompt = "Add folders"
            NSApp.activate(ignoringOtherApps: true)
            panel.begin { result in
              if result == .OK { draft.add(panel.urls) }
            }
          }
        }
        if !draft.roots.isEmpty {
          ScrollView {
            VStack(spacing: 4) {
              ForEach(draft.roots, id: \.self) { path in
                HStack {
                  Image(systemName: "folder").foregroundStyle(.teal)
                  Text(verbatim: path).truncationMode(.middle).lineLimit(1).help(path)
                  Spacer()
                  Button {
                    draft.roots.removeAll { $0 == path }
                  } label: {
                    Image(systemName: "minus.circle")
                  }.buttonStyle(.plain).help("Stop watching this folder").accessibilityLabel(
                    "Remove " + path)
                }.frame(height: 24)
              }
            }
          }.frame(height: CGFloat(min(4, draft.roots.count)) * 28)
        }
        Text(
          "Add parent folders or individual repositories. Removing a folder stops watching it and leaves its files and requests intact."
        )
        .font(.callout).foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("Allowed GitHub owners").font(.headline)
        TextField("username, organization", text: $draft.owners)
        Text(
          "Separate names with commas. Leave empty for local work only. Sync uses GitHub SSH and can push commits."
        ).font(.callout).foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 6) {
        Toggle("Install or update Codex instructions", isOn: $draft.install)
        Text(
          "Optional. Adds a managed section to ~/.codex/AGENTS.md and installs ~/.agents/skills/git-inbox. Keep this app in its final location. Requires Python 3."
        ).font(.callout).foregroundStyle(.secondary)
      }
      if !box.error.isEmpty {
        ScrollView { Text(box.error).foregroundStyle(.red).textSelection(.enabled) }.frame(
          maxHeight: 80)
      }
      Divider()
      HStack {
        Button("Quit") { NSApp.terminate(nil) }
        Spacer()
        if !first {
          Button("Cancel") {
            box.settingUp = false
            box.reset()
            box.refresh()
          }
        }
        Button(draft.install ? "Save and install" : "Save settings") {
          let names = draft.owners.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map {
            $0.lowercased()
          }
          box.configure(
            Workspace(
              root: draft.roots[0], owners: Array(Set(names)).sorted(),
              additionalRoots: Array(draft.roots.dropFirst())), install: draft.install)
        }.buttonStyle(.borderedProminent).disabled(draft.roots.isEmpty)
      }
    }.padding(18).frame(width: 430).fixedSize(horizontal: false, vertical: true)
  }
}
