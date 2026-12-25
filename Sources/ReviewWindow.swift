import AppKit
import SwiftUI

// Both surfaces observe the same Inbox. Opening or closing a window never
// starts a second watcher, rebuilds a preview or interrupts an operation.
@MainActor enum ReviewWindow {
  private static var window: NSWindow?

  static func make(for inbox: Inbox) -> NSWindow {
    let panel = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1024, height: 740),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    panel.title = "Git Inbox"
    panel.isReleasedWhenClosed = false
    // Settings has a compact fixed width. Keep AppKit in charge of the
    // window frame when switching between the form and a flexible review.
    let container = panel.contentView!
    let host = NSHostingView(rootView: Tray(box: inbox, expanded: true))
    host.sizingOptions = []
    host.frame = container.bounds
    host.autoresizingMask = [.width, .height]
    container.addSubview(host)
    panel.contentMinSize = NSSize(width: 740, height: 540)
    return panel
  }

  static func show(_ inbox: Inbox) {
    if window == nil {
      let panel = make(for: inbox)
      panel.center()
      panel.setFrameAutosaveName("GitInboxReview")
      if panel.contentView!.bounds.width < panel.contentMinSize.width {
        panel.setContentSize(NSSize(width: 1024, height: 740))
        panel.center()
      }
      window = panel
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  static func close() { window?.performClose(nil) }
}

private struct ExpandedInbox: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var expandedInbox: Bool {
    get { self[ExpandedInbox.self] }
    set { self[ExpandedInbox.self] = newValue }
  }
}

private struct ReviewHeight: ViewModifier {
  @Environment(\.expandedInbox) var expanded
  let compact: CGFloat

  func body(content: Content) -> some View {
    if expanded {
      content.frame(minHeight: 72, maxHeight: .infinity)
    } else {
      content.frame(height: compact)
    }
  }
}

extension View {
  func reviewHeight(_ compact: CGFloat) -> some View {
    modifier(ReviewHeight(compact: compact))
  }
}
