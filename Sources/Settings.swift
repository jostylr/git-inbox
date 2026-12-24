import CryptoKit
import Foundation

struct Workspace: Codable, Equatable {
  let root: String
  let owners: [String]
  // Keep the original key for 0.9 settings and helpers.
  var additionalRoots: [String]? = nil
  var roots: [String] { [root] + (additionalRoots ?? []) }
  static let home = FileManager.default.homeDirectoryForCurrentUser
  static let legacy = home.appendingPathComponent("ai-repos").path
  static let file = home.appendingPathComponent(".config/git-inbox/settings.json")
  static var current: Workspace? = {
    #if UI_TEST || INBOX_TEST
      return nil
    #else
      return try? load(file)
    #endif
  }()
  static func load(_ url: URL) throws -> Workspace {
    let saved = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    try saved.validate(requireMounted: false)
    return saved
  }
  static func key(_ path: String) -> String {
    SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }
  static func sharedSuffix(_ path: String) -> String {
    path == legacy ? "" : "-" + key(path)
  }
  static func available(_ path: String) -> Bool {
    var folder: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
      && URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path
  }
  func validate(requireMounted: Bool = true) throws {
    var seen = [String]()
    for path in roots {
      guard path.hasPrefix("/"), path != "/", path != Self.home.path,
        URL(fileURLWithPath: path).standardizedFileURL.path == path,
        !path.contains("\n"), !requireMounted || Self.available(path)
      else { throw Issue("Select an existing folder for your repositories. Check " + path) }
      let lower = path.lowercased()
      guard
        !seen.contains(where: {
          lower == $0 || lower.hasPrefix($0 + "/") || $0.hasPrefix(lower + "/")
        })
      else { throw Issue("Choose each folder once. A parent already includes its subfolders.") }
      seen.append(lower)
    }
    guard
      owners.allSatisfy({
        $0.range(of: #"^[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?$"#, options: .regularExpression)
          != nil
      })
    else { throw Issue("Enter GitHub usernames or organization names separated by commas.") }
  }
  func save(to url: URL = file) throws {
    try validate()
    let dir = url.deletingLastPathComponent()
    guard dir.resolvingSymlinksInPath().path == dir.path,
      url.resolvingSymlinksInPath().path == url.path
    else { throw Issue("Check the settings folder for symbolic links.") }
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try JSONEncoder().encode(self).write(to: url, options: .atomic)
  }
  func permits(_ target: String) -> Bool {
    let prefix = "git@github.com:"
    guard target.hasPrefix(prefix), !target.contains("\n") else { return false }
    let pieces = target.dropFirst(prefix.count).split(
      separator: "/", omittingEmptySubsequences: false)
    return pieces.count == 2
      && owners.contains(where: { $0.lowercased() == pieces[0].lowercased() })
      && pieces[1].range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil
      && pieces[1] != "." && pieces[1] != ".."
  }
}

struct RepoLocation: Hashable {
  let root: URL
  let name: String
  var url: URL { name == "." ? root : root.appendingPathComponent(name) }

  // A grouped review lives with its primary. Other folders use opaque IDs,
  // never absolute filesystem paths supplied by a request.
  static func resolve(_ name: String, from root: URL) throws -> RepoLocation {
    guard name.hasPrefix("//") else { return RepoLocation(root: root, name: name) }
    let fields = name.dropFirst(2).split(
      separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    guard fields.count == 2, !fields[1].isEmpty,
      let path = Workspace.current?.roots.first(where: { Workspace.key($0) == fields[0] })
    else { throw Issue("A folder for this review is no longer allowed. Check Settings.") }
    return RepoLocation(
      root: URL(fileURLWithPath: path, isDirectory: true), name: String(fields[1]))
  }
}

struct InboxFolder {
  let root: URL
  let queue: URL
  let shared: URL?
  var directories: [URL] { [queue, shared].compactMap { $0 } }
  init(root: URL, queue: URL? = nil, shared: URL? = nil) {
    self.root = root
    if let queue {
      self.queue = queue
      self.shared = shared
      return
    }
    // A selected checkout must never acquire untracked inbox files.
    let direct = FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
    self.queue =
      direct
      ? Workspace.home.appendingPathComponent(
        ".config/git-inbox/queues/" + Workspace.key(root.path))
      : root.appendingPathComponent("tmp/git-inbox")
    self.shared = URL(fileURLWithPath: "/tmp", isDirectory: true).resolvingSymlinksInPath()
      .appendingPathComponent(
        "git-inbox-" + NSUserName() + Workspace.sharedSuffix(root.path), isDirectory: true)
  }
  static func configured() -> [InboxFolder] {
    (Workspace.current?.roots ?? [Repository.root.path]).map {
      InboxFolder(root: URL(fileURLWithPath: $0, isDirectory: true))
    }
  }
}
