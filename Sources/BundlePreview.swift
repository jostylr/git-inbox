import CryptoKit
import Foundation

// A review has a private object directory. Git can read existing objects from
// the target but cannot see an unrelated branch from the submitting clone.
final class BundlePreview: Equatable {
  let spec: BranchSpec
  let directory: URL
  let repository: Repository
  var archive: URL { directory.appendingPathComponent("request.bundle") }
  static let limit = 128 * 1024 * 1024
  static func == (a: BundlePreview, b: BundlePreview) -> Bool { a.spec == b.spec }

  static func data(_ url: URL, digest: String) throws -> Data {
    let data = try ThreadItem.bytes(url, limit)
    guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
      throw Issue("Bundle changed. Ask the thread to submit a new review.")
    }
    return data
  }

  init(_ item: ThreadItem, _ s: BranchSpec, _ target: Repository, budget: inout Int) throws {
    guard let digest = s.bundle else { throw Issue("Missing bundle digest.") }
    let source = item.url.appendingPathExtension(digest + ".bundle")
    let payload = try Self.data(source, digest: digest)
    guard payload.count <= budget else { throw Issue("Bundle group exceeds 128 MiB.") }
    budget -= payload.count
    let objects = try target.line(["rev-parse", "--path-format=absolute", "--git-path", "objects"])
    guard !objects.contains(":") else { throw Issue("Unsupported object directory.") }
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("git-inbox-" + UUID().uuidString)
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    do {
      let store = dir.appendingPathComponent("objects")
      try fm.createDirectory(at: store, withIntermediateDirectories: false)
      var isolated = target
      isolated.isolatedObjects = (store.path, objects)
      spec = s
      directory = dir
      repository = isolated
      try payload.write(to: archive, options: .withoutOverwriting)
      let expected = s.head + " " + s.bundleRef
      guard try isolated.line(["bundle", "list-heads", archive.path]) == expected else {
        throw Issue("Expected exactly one reviewed branch in the bundle.")
      }
      try isolated.git(["bundle", "verify", archive.path])
      try unpack(into: isolated)
      // Walk the incoming objects and stop on missing trees, commits or blobs.
      try isolated.git([
        "rev-list", "--objects", "--missing=error", "--quiet", s.head, "^" + s.base,
      ])
    } catch {
      try? fm.removeItem(at: dir)
      throw error
    }
  }
  deinit { try? FileManager.default.removeItem(at: directory) }

  private func unpack(into r: Repository) throws {
    try r.git(["-c", "transfer.fsckObjects=true", "bundle", "unbundle", archive.path])
    guard try r.line(["rev-parse", "--verify", spec.head + "^{commit}"]) == spec.head else {
      throw Issue("Bundle does not contain the reviewed commit.")
    }
  }

  // Install objects only. No source ref, tags, remotes or FETCH_HEAD are written.
  func install(into r: Repository) throws {
    guard let digest = spec.bundle, r.path == repository.path, r.isolatedObjects == nil else {
      throw Issue("Wrong bundle destination.")
    }
    _ = try Self.data(archive, digest: digest)
    try unpack(into: r)
  }
}
