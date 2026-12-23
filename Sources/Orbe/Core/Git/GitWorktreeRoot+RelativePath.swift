import Foundation

extension GitWorktreeRoot {
  /// `path` の、作業フォルダ `cwd` からの相対パス（上の階層は `..`）。`cwd` と同じ worktree の外か、`cwd` 自身なら nil。
  static func relativePath(of path: String, from cwd: String) -> String? {
    let target = components(normalizingParent(of: path))
    guard target.starts(with: components(root(of: cwd))) else { return nil }
    let base = components(normalizedPath(cwd))
    let shared = zip(target, base).prefix { $0 == $1 }.count
    let names = target.dropFirst(shared)
    guard !names.isEmpty else { return nil }
    return (Array(repeating: "..", count: base.count - shared) + names).joined(separator: "/")
  }

  /// `path` 自身がシンボリックリンクでもリンク先へ置き換えないよう、親フォルダまでを正規化する。
  private static func normalizingParent(of path: String) -> String {
    let parent = (path as NSString).deletingLastPathComponent
    return (normalizedPath(parent) as NSString)
      .appendingPathComponent((path as NSString).lastPathComponent)
  }

  private static func components(_ path: String) -> [String] {
    (path as NSString).pathComponents
  }
}
