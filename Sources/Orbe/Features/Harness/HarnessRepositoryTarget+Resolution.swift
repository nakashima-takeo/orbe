import Foundation

/// 検証済み git `commonDir` の正準絶対パス。
/// SQLite `BINARY` 主キー照合と一致させるため、等価性とハッシュを生 UTF-8 バイト列で定義する。
struct HarnessGitCommonDir: Equatable, Hashable, Sendable {
  let path: String

  init?(_ path: String) {
    guard HarnessRepositoryScope.isCanonicalScopePath(path) else { return nil }
    self.path = path
  }

  init?(scope: HarnessRepositoryScope) {
    guard scope.kind == .git else { return nil }
    self.init(scope.path)
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.path.utf8.elementsEqual(rhs.path.utf8)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(path.utf8.count)
    for byte in path.utf8 {
      hasher.combine(byte)
    }
  }
}

extension HarnessRepositoryTarget {
  private static let dotGitBytes: [UInt8] = Array(".git".utf8)

  /// タブ `cwd` が `nil` または空文字のときのみ `workspaceRootPath` を返す。
  static func effectivePath(tabCwd: String?, workspaceRootPath: String) -> String {
    if let tabCwd, !tabCwd.isEmpty {
      return tabCwd
    }
    return workspaceRootPath
  }

  static func resolve(tabCwd: String?, workspaceRootPath: String) -> HarnessRepositoryTarget? {
    resolve(path: effectivePath(tabCwd: tabCwd, workspaceRootPath: workspaceRootPath))
  }

  var gitCommonDir: HarnessGitCommonDir? {
    HarnessGitCommonDir(scope: scope)
  }

  var isGitRepository: Bool {
    scope.kind == .git
  }

  var displayName: String {
    let sourcePath = scope.kind == .git ? scope.path : worktreeRoot
    let components = sourcePath.utf8.split(
      separator: UInt8(ascii: "/"),
      omittingEmptySubsequences: true
    )
    guard let last = components.last else { return "/" }
    if scope.kind == .git,
      last.elementsEqual(Self.dotGitBytes),
      components.count >= 2
    {
      return String(bytes: components[components.count - 2], encoding: .utf8) ?? "/"
    }
    return String(bytes: last, encoding: .utf8) ?? "/"
  }
}
