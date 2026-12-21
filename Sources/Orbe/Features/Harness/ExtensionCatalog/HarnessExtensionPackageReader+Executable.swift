import Darwin
import Foundation

extension HarnessExtensionPackageReader {
  enum ExecutableResolution: Equatable, Sendable {
    /// 最終成分自身のシンボリックリンク名を保持した起動パス。
    case resolved(String)
    case absent
    case notExecutable
  }

  /// 直下の `name` が存在しうるか。`ENOENT` と表記（大文字小文字）の不一致だけを不在とみなし、それ以外の失敗は
  /// 後段の読込で診断させるため存在扱いにする。
  func hasOptionalChild(_ name: String) -> Bool {
    var st = stat()
    guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return errno != ENOENT }
    return (try? HarnessFileConfinement.hasExactDirectoryEntry(dirFd: fd, name: name, stat: st))
      ?? true
  }

  /// 境界配下の実行ファイルを層の境界規則で解決する。実体は通常ファイルかつ実行可能であることを確かめ、起動パスには
  /// 最終親ディレクトリの実体パスと最終成分名を返す（`argv[0]` で自身の配置を判定する Python venv などを壊さない）。
  ///
  /// - Throws: `HarnessFileConfinement.Failure` または `HarnessFileConfinement.LayerBudgetExceeded`。
  func resolveExecutablePath(
    _ relativePath: String, budget: inout LayerBudget
  ) throws -> ExecutableResolution {
    switch source {
    case .repository:
      return try resolveRepositoryExecutable(relativePath, budget: &budget)
    case .user:
      return try withUserFinalParent(relativePath, budget: &budget) { parentFd, name in
        guard let fileFd = try Self.openFollowingRegularFile(dirFd: parentFd, name: name) else {
          return ExecutableResolution.absent
        }
        defer { close(fileFd) }
        guard try Self.isExecutable(fileFd: fileFd) else { return .notExecutable }
        guard let parentPath = Self.canonicalResolvedPath(forFD: parentFd) else {
          throw HarnessFileConfinement.Failure.unreadable
        }
        return .resolved(Self.joinedPath(parentPath, name))
      } ?? .absent
    }
  }

  private func resolveRepositoryExecutable(
    _ relativePath: String, budget: inout LayerBudget
  ) throws -> ExecutableResolution {
    let resolved: HarnessFileConfinement.ResolvedTarget
    do {
      resolved = try HarnessFileConfinement.resolveBeneath(
        boundaryFd: fd, target: relativePath, exactCase: true
      ) { try budget.consumeResolutionSteps(1) }
    } catch HarnessFileConfinement.Failure.notFound {
      return .absent
    }
    switch resolved {
    case .regularFile(let fileFd, _, _, let entryPath):
      defer { close(fileFd) }
      guard try Self.isExecutable(fileFd: fileFd) else { return .notExecutable }
      return .resolved(Self.canonicalizeResolvedPath(entryPath))
    case .directory(let dirFd, _, _):
      close(dirFd)
      throw HarnessFileConfinement.Failure.notARegularFile
    }
  }

  /// 開いた実体ファイルのパスに対する実行権限。
  private static func isExecutable(fileFd: Int32) throws -> Bool {
    guard let target = HarnessPOSIXConfinement.resolvedPath(forFD: fileFd) else {
      throw HarnessFileConfinement.Failure.unreadable
    }
    return access(target, X_OK) == 0
  }
}
