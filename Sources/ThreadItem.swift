import CryptoKit
import Foundation

struct BranchSpec: Codable, Equatable {
  let repo, base, branch, head: String
  var bundle: String? = nil
  var recordOnly: Bool { bundle == nil && branch == "main" }
  var bundleRef: String { branch == "HEAD" ? "HEAD" : sourceRef }
  var importName: String { "git-inbox/import-" + String(head.prefix(12)) }
  var sourceRef: String { "refs/heads/" + branch }
  var protectedName: Bool {
    ["main", "master", "develop", "development", "release", "staging", "production", "trunk"]
      .contains(branch.lowercased())
  }
}

struct ThreadRequest: Codable, Equatable {
  enum Kind: String, Codable { case review, notify, bundle }
  let kind: Kind
  let thread, title, text, date: String
  let members: [BranchSpec]
  func validate() throws {
    func plain(_ s: String, _ n: Int, _ multiline: Bool = false) -> Bool {
      !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && s.utf8.count <= n
        && s.unicodeScalars.allSatisfy { u in
          (multiline && u == "\n")
            || (u.properties.generalCategory != .format
              && !CharacterSet.controlCharacters.contains(u) && !CharacterSet.newlines.contains(u))
        }
    }
    guard plain(thread, 180), plain(title, 200), plain(text, 16000, true), plain(date, 20),
      ISO8601DateFormatter().date(from: date) != nil, date.hasSuffix("Z")
    else { throw Issue("Invalid request metadata.") }
    if kind == .notify {
      guard members.isEmpty, ["input", "access"].contains(title) else {
        throw Issue("Invalid notification.")
      }
      return
    }
    guard (kind == .bundle) == members.contains(where: { $0.bundle != nil }),
      (1...32).contains(members.count),
      Set(members.map { $0.repo.lowercased() }).count == members.count
    else { throw Issue("Use distinct repositories.") }
    for (i, m) in members.enumerated() {
      if m.repo.hasPrefix("//") {
        let parts = m.repo.dropFirst(2).split(
          separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard i < members.count - 1, parts.count == 2, parts[0].count == 16,
          parts[0].allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { throw Issue("Invalid folder identifier.") }
        try m.probe(named: String(parts[1])).validate()
      } else {
        try m.probe.validate()
      }
      if let digest = m.bundle {
        guard digest.utf8.count == 64, digest.allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
          throw Issue("Invalid bundle identifier.")
        }
      }
      guard plain(m.branch, 1024), !m.branch.hasPrefix("-"), !m.branch.contains(".."),
        !m.head.isEmpty, m.base.count == m.head.count,
        m.base.allSatisfy({ $0.isHexDigit && $0.isASCII }),
        m.recordOnly ? (i > 0 && i == members.count - 1 && m.head == m.base) : m.head != m.base
      else { throw Issue("Invalid branch or revision.") }
    }
  }
}
extension BranchSpec {
  var probe: Proposal { probe(named: repo) }
  func probe(named name: String) -> Proposal {
    Proposal(repo: name, branch: branch, head: head, message: "", action: .fetch, files: [])
  }
}

struct ThreadItem: Equatable, Identifiable {
  let url: URL
  let message: ThreadRequest
  let digest: String
  var id: String { url.lastPathComponent + digest }
  var reply: URL { url.appendingPathExtension("result") }
  struct Reply: Codable { let digest, result: String }
  static func bytes(_ url: URL, _ limit: Int) throws -> Data {
    let a = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
    guard a.isRegularFile == true, a.isSymbolicLink == false, (a.fileSize ?? Int.max) <= limit
    else { throw Issue("Invalid queue file.") }
    return try Data(contentsOf: url)
  }
  static func read(_ url: URL) throws -> Self {
    guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else {
      throw Issue("Invalid request id.")
    }
    let data = try bytes(url, 131072)
    let m = try JSONDecoder().decode(ThreadRequest.self, from: data)
    try m.validate()
    return Self(
      url: url, message: m,
      digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
  }
  func finished() throws -> Receipt? {
    guard FileManager.default.fileExists(atPath: reply.path) else { return nil }
    let r = try JSONDecoder().decode(Reply.self, from: Self.bytes(reply, 65535))
    guard r.digest == digest else { throw Issue("Request changed after completion.") }
    let when =
      try reply.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      ?? .distantPast
    return Receipt(
      id: id, result: r.result + " · " + message.thread + " · " + message.title, date: when)
  }
  func respond(_ result: String) throws {
    guard try Self.read(url) == self else { throw Issue("Request was replaced.") }
    let data = try JSONEncoder().encode(Reply(digest: digest, result: result))
    try data.write(to: reply, options: .withoutOverwriting)
  }
}

struct Receipt: Codable {
  let id, result: String
  let date: Date
}
