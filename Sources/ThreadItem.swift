import CryptoKit
import Darwin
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
  var supersedes: String? = nil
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
    if let prior = supersedes {
      guard kind != .notify, UUID(uuidString: prior)?.uuidString.lowercased() == prior else {
        throw Issue("Invalid previous review ID.")
      }
    }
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
    if let prior = m.supersedes {
      // The old receipt is the last step in publishing a replacement. Never
      // offer both reviews for approval, even if the helper was interrupted.
      let old = url.deletingLastPathComponent().appendingPathComponent(prior + ".inbox")
      if FileManager.default.fileExists(atPath: old.path) {
        let receipt = try JSONDecoder().decode(
          Reply.self, from: bytes(old.appendingPathExtension("result"), 65535))
        let hash = SHA256.hash(data: try bytes(old, 131072)).map { String(format: "%02x", $0) }.joined()
        guard receipt.digest == hash,
          receipt.result == "Superseded by " + url.deletingPathExtension().lastPathComponent
        else { throw Issue("Incomplete review replacement.") }
      }
    }
    return Self(
      url: url, message: m,
      digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
  }
  // Match the helper's flock. Hold through all Git effects and the receipt.
  // Merely viewing a preview leaves the request retractable.
  func lockDecision() throws -> FileHandle {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw Issue("Cannot open the pending review.") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      try? handle.close()
      throw Issue("This review is being updated. Check its status again.")
    }
    return handle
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
