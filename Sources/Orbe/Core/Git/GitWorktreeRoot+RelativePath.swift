import Foundation

extension GitWorktreeRoot {
  static func relativePath(of path: String, from cwd: String) -> String? {
    let target = components(normalizingParent(of: path))
    guard target.starts(with: components(root(of: cwd))) else { return nil }
    let base = components(normalizedPath(cwd))
    let shared = zip(target, base).prefix { $0 == $1 }.count
    let names = target.dropFirst(shared)
    guard !names.isEmpty else { return nil }
    return (Array(repeating: "..", count: base.count - shared) + names).joined(separator: "/")
  }

  private static func normalizingParent(of path: String) -> String {
    let parent = (path as NSString).deletingLastPathComponent
    return (normalizedPath(parent) as NSString)
      .appendingPathComponent((path as NSString).lastPathComponent)
  }

  private static func components(_ path: String) -> [String] {
    (path as NSString).pathComponents
  }
}
