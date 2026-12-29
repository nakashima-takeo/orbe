import Foundation

enum GitWorktreeExclude {
  struct Entry {
    let relativePath: String
    var pattern: String { "/\(relativePath)/" }
    var checkPath: String { "\(relativePath)/" }
  }

  static let comment = "# Orbe: worktree location"

  static func entry(worktreePath: String, worktreeRoot: String, parentIsNew: Bool) -> Entry? {
    let root = WorktreePathTemplate.lexicallyStandardized(worktreeRoot)
    let path = WorktreePathTemplate.lexicallyStandardized(worktreePath)
    guard (root.utf8.first == UInt8(ascii: "/")) == (path.utf8.first == UInt8(ascii: "/")) else {
      return nil
    }
    let rootParts = root.unicodeScalars.split(separator: "/").map(String.init)
    let pathParts = path.unicodeScalars.split(separator: "/").map(String.init)
    guard !rootParts.isEmpty, pathParts.count > rootParts.count,
      zip(pathParts, rootParts).allSatisfy(==)
    else { return nil }
    let components = Array(pathParts[rootParts.count...])
    let parent = components.dropLast()
    let target = parentIsNew && !parent.isEmpty ? Array(parent) : components
    let relativePath = target.joined(separator: "/")
    guard !relativePath.utf8.contains(0x0A), !relativePath.utf8.contains(0x0D) else { return nil }
    return Entry(relativePath: relativePath)
  }

  @discardableResult
  static func append(_ entry: Entry, toCommonDir commonDir: String) -> Bool {
    let infoDir = (commonDir as NSString).appendingPathComponent("info")
    let file = (infoDir as NSString).appendingPathComponent("exclude")
    let manager = FileManager.default
    var existing = Data()
    if manager.fileExists(atPath: file) {
      guard let bytes = manager.contents(atPath: file) else { return false }
      existing = bytes
    }
    if contains(existing, line: entry.pattern) { return true }
    try? manager.createDirectory(atPath: infoDir, withIntermediateDirectories: true)
    let separator = existing.isEmpty || existing.last == 0x0A ? "" : "\n"
    let addition = Data((separator + "\(comment)\n\(entry.pattern)\n").utf8)
    guard let handle = FileHandle(forWritingAtPath: file) else {
      return (try? addition.write(to: URL(fileURLWithPath: file))) != nil
    }
    defer { try? handle.close() }
    guard (try? handle.seekToEnd()) != nil, (try? handle.write(contentsOf: addition)) != nil
    else { return false }
    return true
  }

  private static func contains(_ data: Data, line pattern: String) -> Bool {
    let target = Array(pattern.utf8)
    let blanks: Set<UInt8> = [0x20, 0x09, 0x0D]
    return data.split(separator: 0x0A, omittingEmptySubsequences: false).contains { line in
      var bytes = Array(line)
      while let first = bytes.first, blanks.contains(first) { bytes.removeFirst() }
      while let last = bytes.last, blanks.contains(last) { bytes.removeLast() }
      return bytes == target
    }
  }
}

extension GitRepo {
  func applyWorktreeExclude(
    _ entry: GitWorktreeExclude.Entry?, worktreeRoot: String,
    handle: GitRunner.Handle = .init(), completion: @escaping () -> Void
  ) {
    guard let entry, !handle.isCancelled else {
      completion()
      return
    }
    runner.run(
      ["check-ignore", "-q", "--", entry.checkPath], cwd: worktreeRoot, handle: handle
    ) { [commonDir] output in
      if !handle.isCancelled, !output.isSuccess {
        GitWorktreeExclude.append(entry, toCommonDir: commonDir)
      }
      completion()
    }
  }
}
