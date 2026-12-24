import CryptoKit
import Foundation

struct Workspace: Codable, Equatable {
  let root: String
  let owners: [String]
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
    try saved.validate()
    return saved
  }
  static func sharedSuffix(_ path: String) -> String {
    if path == legacy { return "" }
    let hash = SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }
    return "-" + hash.joined()
  }
  func validate() throws {
    let url = URL(fileURLWithPath: root)
    var folder: ObjCBool = false
    guard root.hasPrefix("/"), url.resolvingSymlinksInPath().path == root,
      root != "/", root != Self.home.path, !root.contains("\n"),
      FileManager.default.fileExists(atPath: root, isDirectory: &folder), folder.boolValue
    else { throw Issue("Select an existing, dedicated folder for your repositories.") }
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
