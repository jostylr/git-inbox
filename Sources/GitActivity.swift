import Foundation

// One instance per user action, including all the repositories in a batch.
// Only the detached Git worker and its two pipe readers write here. The tray
// samples a bounded snapshot so a noisy hook cannot flood the main queue.
final class GitActivity: @unchecked Sendable {
  static let current = TaskLocal<GitActivity?>(wrappedValue: nil)
  private let lock = NSLock()
  private let started = ContinuousClock.now
  private var stopped: ContinuousClock.Instant?
  private var command = "Preparing Git…"
  private var lines = [String]()
  private var partial = ["", ""]
  private var tests = Tests()

  struct Snapshot {
    let command, output, elapsed: String
    let tests: Tests
  }

  func perform<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated) {
      try Self.current.withValue(self, operation: work)
    }.value
  }

  func finish() {
    lock.withLock { stopped = .now }
  }

  var hasOutput: Bool {
    lock.withLock { !lines.isEmpty }
  }

  func snapshot() -> Snapshot {
    lock.withLock {
      let seconds = Int(started.duration(to: stopped ?? .now).components.seconds)
      let elapsed = String(format: "%d:%02d", seconds / 60, seconds % 60)
      var displayTests = tests
      for line in partial where line.hasPrefix("[") {
        displayTests.read(line)
      }
      return Snapshot(
        command: command,
        output: (lines + partial.filter { !$0.isEmpty }).joined(separator: "\n"),
        elapsed: elapsed, tests: displayTests)
    }
  }

  // Never echo arbitrary arguments, configuration, file data or plumbing output.
  func begin(_ args: [String], repo: String) -> Bool {
    var args = args[...]
    while args.first == "-c" { args = args.dropFirst(2) }
    guard let verb = args.first else { return false }
    let visible = ["push", "fetch", "commit", "merge", "switch", "add"].contains(verb)
    lock.withLock {
      command = "git " + verb + (verb == "push" && args.contains("--dry-run") ? " --dry-run" : "")
      if visible {
        tests = Tests()
        append("› \(repo)  ·  \(command)")
      }
    }
    return visible
  }

  private func append(_ line: String) {
    lines.append(String(line.prefix(512)))
    if lines.count > 120 { lines.removeFirst() }
  }

  private static let ansi = try! NSRegularExpression(pattern: #"\x1B\[[0-?]*[ -/]*[@-~]"#)
  func receive(_ bytes: Data, stream: Int, complete: Bool) {
    let raw = String(decoding: bytes, as: UTF8.self)
    let line = Self.ansi.stringByReplacingMatches(
      in: raw,
      range: NSRange(raw.startIndex..., in: raw), withTemplate: ""
    )
    .trimmingCharacters(in: .whitespacesAndNewlines)
    lock.withLock {
      partial[stream] = ""
      guard !line.isEmpty else { return }
      if complete {
        tests.read(line)
        append(line)
      } else {
        partial[stream] = String(line.prefix(512))
      }
    }
  }

  // Keep UTF-8 and escape sequences intact across reads. A carriage return
  // overwrites a progress line, while CRLF terminates an ordinary line.
  struct Reader {
    let activity: GitActivity
    let stream: Int
    private var pending = Data()
    private var carriage = false

    init(_ activity: GitActivity, stream: Int) {
      self.activity = activity
      self.stream = stream
    }

    mutating func feed(_ chunk: Data) {
      for byte in chunk {
        if carriage {
          carriage = false
          if byte != 10 { pending.removeAll(keepingCapacity: true) }
        }
        if byte == 10 || byte == 13 {
          carriage = byte == 13
          activity.receive(pending, stream: stream, complete: !carriage)
          if !carriage { pending.removeAll(keepingCapacity: true) }
        } else if pending.count < 4096 {
          pending.append(byte)
        }
      }
      if !pending.isEmpty && !carriage {
        activity.receive(pending, stream: stream, complete: false)
      }
    }

    func finish() {
      if !pending.isEmpty { activity.receive(pending, stream: stream, complete: true) }
    }
  }

  struct Tests {
    private(set) var total: Int?
    private(set) var completed = 0
    private(set) var failed = 0
    private(set) var latest = ""
    private(set) var current: Int?
    private static let suite = try! NSRegularExpression(pattern: #"^Running (\d+) tests?\b"#)
    private static let result = try! NSRegularExpression(
      pattern: #"^(✓|✔|✘|✖|×|x|ok|not ok|-)\s+(\d+)\s+(.*)$"#)
    private static let position = try! NSRegularExpression(pattern: #"^\[(\d+)/(\d+)\]\s+(.+)"#)

    mutating func read(_ line: String) {
      let text = line as NSString
      let range = NSRange(location: 0, length: text.length)
      if let m = Self.suite.firstMatch(in: line, range: range),
        let n = Int(text.substring(with: m.range(at: 1))), n > 0
      {
        self = Tests()
        total = n
      } else if let m = Self.position.firstMatch(in: line, range: range),
        let i = Int(text.substring(with: m.range(at: 1))),
        let n = Int(text.substring(with: m.range(at: 2))), i > 0, i <= n
      {
        if total != n { self = Tests() }
        total = n
        current = i
        latest = text.substring(with: m.range(at: 3))
      } else if let m = Self.result.firstMatch(in: line, range: range) {
        let mark = text.substring(with: m.range(at: 1))
        let tap = mark == "ok" || mark == "not ok"
        guard tap || total != nil else { return }
        if let total, completed >= total { return }
        let title = text.substring(with: m.range(at: 3))
        guard !title.contains("(retry #") else { return }
        current = nil
        completed += 1
        if ["✘", "✖", "×", "x", "not ok"].contains(mark) { failed += 1 }
        latest = title
      } else if total == nil && (line.hasPrefix("✔ ") || line.hasPrefix("✖ ")) {
        completed += 1
        if line.hasPrefix("✖ ") { failed += 1 }
        latest = String(line.dropFirst(2))
      }
    }
  }
}
