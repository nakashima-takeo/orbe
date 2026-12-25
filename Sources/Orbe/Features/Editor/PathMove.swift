import Foundation

struct PathMove: Equatable {
  let from: String
  let to: String
  private let ignoresCase: Bool

  init(renaming path: String, to name: String) {
    from = Self.itemPath(path)
    let parent = (from as NSString).deletingLastPathComponent
    to = (parent as NSString).appendingPathComponent(name)
    let volume = try? URL(fileURLWithPath: parent).resourceValues(
      forKeys: [.volumeSupportsCaseSensitiveNamesKey])
    ignoresCase = volume?.volumeSupportsCaseSensitiveNames == false
  }

  private init(from: String, to: String, ignoresCase: Bool) {
    self.from = from
    self.to = to
    self.ignoresCase = ignoresCase
  }

  static func itemPath(_ path: String) -> String {
    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil else {
      return GitWorktreeRoot.normalizedPath(evenIfMissing: path)
    }
    let parent = GitWorktreeRoot.normalizedPath((path as NSString).deletingLastPathComponent)
    return (parent as NSString).appendingPathComponent((path as NSString).lastPathComponent)
  }

  func destination(of path: String) -> String? {
    guard path == from || path.hasPrefix(from + "/") else { return nil }
    return to + path.dropFirst(from.count)
  }

  func relative(to root: String) -> PathMove? {
    let prefix = root + "/"
    guard from.hasPrefix(prefix), to.hasPrefix(prefix) else { return nil }
    return PathMove(
      from: String(from.dropFirst(prefix.count)), to: String(to.dropFirst(prefix.count)),
      ignoresCase: ignoresCase)
  }

  func isSamePlace(_ lhs: String, _ rhs: String) -> Bool {
    ignoresCase ? lhs.caseInsensitiveCompare(rhs) == .orderedSame : lhs == rhs
  }
}
