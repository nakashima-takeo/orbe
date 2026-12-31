import Darwin
import Foundation

extension HarnessExtensionPackageReader {
  enum ExecutableResolution: Equatable, Sendable {
    case resolved(String)
    case absent
    case notExecutable
  }

  func hasOptionalChild(_ name: String) -> Bool {
    var st = stat()
    guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return errno != ENOENT }
    return (try? HarnessFileConfinement.hasExactDirectoryEntry(dirFd: fd, name: name, stat: st))
      ?? true
  }

  func isLink(_ name: String) -> Bool {
    var st = stat()
    return fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 && st.st_mode & S_IFMT == S_IFLNK
  }

  func resolveExecutablePath(
    _ relativePath: String, budget: inout LayerBudget
  ) throws -> ExecutableResolution {
    switch confinement {
    case .strict:
      return try resolveConfinedExecutable(relativePath, budget: &budget)
    case .followingLinks:
      return try withFollowedFinalParent(relativePath, budget: &budget) { parentFd, name in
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

  private func resolveConfinedExecutable(
    _ relativePath: String, budget: inout LayerBudget
  ) throws -> ExecutableResolution {
    switch try resolveBeneath(relativePath, budget: &budget) {
    case .regularFile(let fileFd, _, _, let entryPath):
      defer { close(fileFd) }
      guard try Self.isExecutable(fileFd: fileFd) else { return .notExecutable }
      return .resolved(Self.canonicalizeResolvedPath(entryPath))
    case .directory(let dirFd, _, _):
      close(dirFd)
      throw HarnessFileConfinement.Failure.notARegularFile
    case nil:
      return .absent
    }
  }

  private static func isExecutable(fileFd: Int32) throws -> Bool {
    guard let target = HarnessPOSIXConfinement.resolvedPath(forFD: fileFd) else {
      throw HarnessFileConfinement.Failure.unreadable
    }
    return access(target, X_OK) == 0
  }
}
