import Foundation

enum GitWorktreeRoot {
  static func normalizedPath(_ path: String) -> String {
    ((path as NSString).standardizingPath as NSString).resolvingSymlinksInPath
  }

  static func normalizedPath(evenIfMissing path: String) -> String {
    resolvedPath(path).path
  }

  private static func resolvedPath(_ path: String) -> (path: String, ancestor: String) {
    var existing = ""
    var missing = (path as NSString).pathComponents[...]
    while let component = missing.first {
      let next = (existing as NSString).appendingPathComponent(component)
      guard FileManager.default.fileExists(atPath: next) else { break }
      existing = next
      missing = missing.dropFirst()
    }
    let ancestor = normalizedPath(existing)
    let combined = (ancestor as NSString).appendingPathComponent(missing.joined(separator: "/"))
    return (combined, ancestor)
  }

  static func worktreePathKey(for path: String) -> String {
    guard !path.isEmpty, !path.utf8.contains(0) else { return "" }
    let resolved = resolvedPath(WorktreePathTemplate.lexicallyStandardized(path))
    let ancestor = resolved.ancestor.isEmpty ? "/" : resolved.ancestor
    let volume = try? URL(fileURLWithPath: ancestor).resourceValues(
      forKeys: [.volumeSupportsCaseSensitiveNamesKey])
    guard volume?.volumeSupportsCaseSensitiveNames == false else { return resolved.path }
    return resolved.path.precomposedStringWithCanonicalMapping.lowercased()
  }

  static func sameWorktreePath(_ lhs: String, _ rhs: String) -> Bool {
    let left = worktreePathKey(for: lhs)
    let right = worktreePathKey(for: rhs)
    guard !left.isEmpty, !right.isEmpty else { return false }
    if left == right { return true }
    var a = stat()
    var b = stat()
    return stat(lhs, &a) == 0 && stat(rhs, &b) == 0
      && a.st_dev == b.st_dev && a.st_ino == b.st_ino
  }

  static func root(of path: String) -> String {
    locate(cwd: path) ?? normalizedPath(path)
  }

  static func locate(cwd: String) -> String? {
    var dir = normalizedPath(cwd)
    while true {
      if FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(".git")) {
        return normalizedPath(dir)
      }
      let parent = (dir as NSString).deletingLastPathComponent
      guard parent != dir else { return nil }
      dir = parent
    }
  }

  static func branch(at root: String) -> String? {
    let prefix = "ref: refs/heads/"
    guard let gitDir = GitWorktreeOperationProbe.gitDir(worktreeAt: root),
      let head = GitWorktreeOperationProbe.readSmallRegularFile(
        atPath: (gitDir as NSString).appendingPathComponent("HEAD")),
      let line = head.split(whereSeparator: \.isNewline).first, line.hasPrefix(prefix)
    else { return nil }
    let name = String(line.dropFirst(prefix.count))
    guard !name.isEmpty, !name.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else {
      return nil
    }
    return name
  }

  static func splitValidWorktreeRelativePath(_ relativePath: String) -> [String]? {
    guard !relativePath.isEmpty, !relativePath.utf8.contains(0) else { return nil }
    let slices = relativePath.utf8.split(
      separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
    var components: [String] = []
    components.reserveCapacity(slices.count)
    for slice in slices {
      guard let component = String(validating: slice, as: UTF8.self),
        !component.isEmpty, component != ".", component != "..", component.lowercased() != ".git"
      else { return nil }
      components.append(component)
    }
    return components
  }

  static func isValidWorktreeRelativePath(_ relativePath: String) -> Bool {
    splitValidWorktreeRelativePath(relativePath) != nil
  }
}
