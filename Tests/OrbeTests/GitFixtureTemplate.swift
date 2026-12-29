import Foundation
import OrbeTestSupport

@testable import Orbe

final class GitFixtureTemplate {
  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  private struct Built {
    let url: URL
    let trackedWorktrees: [String]
  }

  private let name: String
  private let build: (URL) throws -> Void
  private var built: Built?

  init(name: String, build: @escaping (URL) throws -> Void) {
    self.name = name
    self.build = build
  }

  func copy(to destination: URL) throws {
    let built = try self.built ?? make()
    self.built = built
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: built.url, to: destination)
    try Self.setOwnerWrite(true, under: destination)
    for relative in built.trackedWorktrees {
      try Self.git(["update-index", "-q", "--refresh"], in: Self.path(relative, in: destination))
    }
  }

  @discardableResult
  static func git(_ args: [String], in cwd: String) throws -> GitRunner.Output {
    let output = GitRunner.shared.runSync(args, cwd: cwd)
    guard output.isSuccess else {
      throw Failure(description: "git \(args.joined(separator: " ")): \(output.stderrText)")
    }
    return output
  }

  private func make() throws -> Built {
    let url = TestScratch.root.appendingPathComponent("\(name)-\(UUID().uuidString)")
    do {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      try build(url)
      let tracked = try Self.settleTrackedWorktrees(under: url)
      try Self.setOwnerWrite(false, under: url)
      return Built(url: url, trackedWorktrees: tracked)
    } catch {
      try? Self.setOwnerWrite(true, under: url)
      try? FileManager.default.removeItem(at: url)
      throw error
    }
  }

  private static func settleTrackedWorktrees(under root: URL) throws -> [String] {
    var result: [String] = []
    for relative in directories(under: root) where !relative.split(separator: "/").contains(".git")
    {
      let worktree = path(relative, in: root)
      var isDirectory: ObjCBool = false
      guard
        FileManager.default.fileExists(
          atPath: (worktree as NSString).appendingPathComponent(".git"), isDirectory: &isDirectory),
        isDirectory.boolValue
      else { continue }
      let files = try git(["ls-files", "-z"], in: worktree).stdoutText
        .split(separator: "\0").map(String.init)
      guard !files.isEmpty else { continue }
      for file in files { try backdate((worktree as NSString).appendingPathComponent(file)) }
      try git(["update-index", "-q", "--refresh"], in: worktree)
      result.append(relative)
    }
    return result
  }

  private static func backdate(_ path: String) throws {
    let past = timeval(tv_sec: time(nil) - 60, tv_usec: 0)
    guard lutimes(path, [past, past]) == 0 else { throw Failure(description: "lutimes \(path)") }
  }

  private static func directories(under root: URL) -> [String] {
    var result = [""]
    let enumerator = FileManager.default.enumerator(atPath: root.path)
    while let relative = enumerator?.nextObject() as? String {
      if enumerator?.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
        result.append(relative)
      }
    }
    return result
  }

  private static func path(_ relative: String, in root: URL) -> String {
    (root.path as NSString).appendingPathComponent(relative)
  }

  private static func setOwnerWrite(_ writable: Bool, under root: URL) throws {
    for relative in directories(under: root) {
      let directory = path(relative, in: root)
      var info = stat()
      guard lstat(directory, &info) == 0 else { throw Failure(description: "lstat \(directory)") }
      let mode = writable ? info.st_mode | S_IWUSR : info.st_mode & ~S_IWUSR
      guard chmod(directory, mode & 0o7777) == 0 else {
        throw Failure(description: "chmod \(directory)")
      }
    }
  }
}
