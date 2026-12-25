import SwiftUI

struct ActivityPanel: View {
  let activity: GitActivity
  var live = true
  private final class Display: ObservableObject {
    @Published var paused: String?
  }
  @StateObject private var display = Display()

  var body: some View {
    if live {
      TimelineView(.periodic(from: .now, by: 0.25)) { _ in
        panel(activity.snapshot())
      }
    } else {
      panel(activity.snapshot())
    }
  }

  private func panel(_ state: GitActivity.Snapshot) -> some View {
    let tests = state.tests
    let output = display.paused ?? state.output
    return VStack(alignment: .leading, spacing: 9) {
      HStack {
        Label(live ? state.command : "Last Git output", systemImage: "terminal")
          .font(.headline).lineLimit(1)
        Spacer()
        if live && !state.output.isEmpty {
          Button(display.paused == nil ? "Pause output" : "Resume live output") {
            display.paused = display.paused == nil ? state.output : nil
          }.controlSize(.small).help("Pauses the display only. Git keeps running.")
        }
        Label(state.elapsed, systemImage: "clock").monospacedDigit()
          .accessibilityLabel("Elapsed time " + state.elapsed)
      }
      if tests.total != nil || tests.completed > 0 {
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            if let total = tests.total {
              if let current = tests.current {
                Text("Test \(current) of \(total)")
              } else {
                Text("\(tests.completed) of \(total) tests finished")
              }
            } else {
              Text("\(tests.completed) tests finished")
            }
            Spacer()
            if tests.failed > 0 {
              Label("\(tests.failed) failed", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            }
          }.font(.callout.weight(.medium)).monospacedDigit()
          if let total = tests.total {
            let value = tests.current.map { $0 - 1 } ?? tests.completed
            ProgressView(value: Double(min(value, total)), total: Double(total))
              .tint(.teal).accessibilityLabel("Test progress")
          }
          if !tests.latest.isEmpty {
            Text(verbatim: tests.latest).lineLimit(1).truncationMode(.middle)
              .font(.callout).foregroundStyle(.secondary).help(tests.latest)
          }
        }
      }
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: output.isEmpty ? "Waiting for Git output…" : output)
              .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(height: 1).id("end")
          }.padding(10)
        }
        .task(id: output) { proxy.scrollTo("end", anchor: .bottom) }
      }.reviewHeight(live ? 170 : 260)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }
  }
}

struct LastOutput: View {
  let activity: GitActivity
  private final class Popover: ObservableObject {
    @Published var showing = false
  }
  @StateObject private var popover = Popover()
  var body: some View {
    Button {
      popover.showing.toggle()
    } label: {
      Image(systemName: "terminal")
    }.help("Last Git output").accessibilityLabel("Last Git output")
      .popover(isPresented: $popover.showing) {
        ActivityPanel(activity: activity, live: false).environment(\.expandedInbox, false).padding(16).frame(width: 560)
      }
  }
}
