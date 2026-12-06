import Darwin
import Foundation

/// リポジトリ信頼スコープの種別。`git`（正規化 `commonDir`）と `directory`（正規化 root）を分離し衝突を防ぐ。
enum HarnessRepositoryScopeKind: String, Codable, Equatable, Hashable, Sendable {
  case git
  case directory
}

/// 信頼記録のスコープキー。生成時にファイルシステム非依存の正準絶対パス不変条件を強制する。
struct HarnessRepositoryScope: Equatable, Hashable, Sendable {
  private static let forbiddenMacOSPrefixes = ["/private/tmp", "/private/var", "/private/etc"]

  let kind: HarnessRepositoryScopeKind
  let path: String

  init?(kind: HarnessRepositoryScopeKind, path: String) {
    guard Self.isCanonicalScopePath(path) else { return nil }
    self.kind = kind
    self.path = path
  }

  static func gitCommonDir(_ path: String) -> HarnessRepositoryScope? {
    HarnessRepositoryScope(kind: .git, path: path)
  }

  static func directory(_ path: String) -> HarnessRepositoryScope? {
    HarnessRepositoryScope(kind: .directory, path: path)
  }

  /// ファイルシステムに触れない純字句の正準絶対パス検査。
  /// 書込側・起動時 DB 全列検査・スコープ生成の 3 か所で共有する。
  static func isCanonicalScopePath(_ path: String) -> Bool {
    guard path.hasPrefix("/"), !path.contains("\0") else { return false }
    if path == "/" { return true }
    guard !path.hasSuffix("/") else { return false }
    for prefix in forbiddenMacOSPrefixes where path == prefix || path.hasPrefix(prefix + "/") {
      return false
    }
    let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    for component in components {
      if component.isEmpty || component == "." || component == ".." {
        return false
      }
    }
    return true
  }

  fileprivate static func canonicalizeMacOSPrefix(_ path: String) -> String {
    for prefix in forbiddenMacOSPrefixes {
      if path == prefix {
        return String(path.dropFirst("/private".count))
      }
      if path.hasPrefix(prefix + "/") {
        return String(path.dropFirst("/private".count))
      }
    }
    return path
  }
}

/// ハーネス層共通の同期リポジトリ解決結果。linked worktree は 3 点所有検証を通過した場合のみ `git` 扱いとする。
struct HarnessRepositoryTarget: Equatable, Hashable, Sendable {
  let worktreeRoot: String
  let scope: HarnessRepositoryScope

  static func resolve(path: String) -> HarnessRepositoryTarget? {
    guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
    let located =
      GitWorktreeRoot.locate(cwd: path)
      ?? (GitWorktreeRoot.normalizedPath(evenIfMissing: path) as NSString).standardizingPath
    let worktreeRoot = HarnessRepositoryScope.canonicalizeMacOSPrefix(located)
    guard let fallbackScope = HarnessRepositoryScope.directory(worktreeRoot) else { return nil }
    let fallback = HarnessRepositoryTarget(worktreeRoot: worktreeRoot, scope: fallbackScope)

    let dotGit = (worktreeRoot as NSString).appendingPathComponent(".git")
    let dotGitFd = open(dotGit, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard dotGitFd >= 0 else { return fallback }
    defer { close(dotGitFd) }

    var dotGitStat = stat()
    guard fstat(dotGitFd, &dotGitStat) == 0 else { return fallback }

    switch dotGitStat.st_mode & S_IFMT {
    case S_IFDIR:
      guard let scope = resolveMainWorktreeScope(dotGit: dotGit, dotGitFd: dotGitFd) else {
        return fallback
      }
      return HarnessRepositoryTarget(worktreeRoot: worktreeRoot, scope: scope)
    case S_IFREG:
      guard
        let scope = resolveLinkedWorktreeScope(
          worktreeRoot: worktreeRoot,
          dotGitFd: dotGitFd,
          dotGitStat: dotGitStat
        )
      else {
        return fallback
      }
      return HarnessRepositoryTarget(worktreeRoot: worktreeRoot, scope: scope)
    default:
      return fallback
    }
  }

  private static func resolveMainWorktreeScope(
    dotGit: String, dotGitFd: Int32
  ) -> HarnessRepositoryScope? {
    let normalized = HarnessRepositoryScope.canonicalizeMacOSPrefix(
      GitWorktreeRoot.normalizedPath(dotGit))
    guard let fdPath = normalizedPath(ofFd: dotGitFd), fdPath == normalized else { return nil }
    return HarnessRepositoryScope.gitCommonDir(normalized)
  }

  private static func resolveLinkedWorktreeScope(
    worktreeRoot: String,
    dotGitFd: Int32,
    dotGitStat: stat
  ) -> HarnessRepositoryScope? {
    guard let text = GitWorktreeOperationProbe.readSmallRegularFile(fd: dotGitFd),
      let rawGitDir = GitWorktreeOperationProbe.parseGitDirPointer(
        from: text, worktreeAt: worktreeRoot)
    else { return nil }

    let normalizedGitDir = HarnessRepositoryScope.canonicalizeMacOSPrefix(
      GitWorktreeRoot.normalizedPath(rawGitDir))
    guard let parts = parseWorktreeGitDirLayout(normalizedGitDir),
      let gitScope = HarnessRepositoryScope.gitCommonDir(parts.commonDir)
    else { return nil }

    let commonFd = open(parts.commonDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard commonFd >= 0 else { return nil }
    defer { close(commonFd) }

    var commonStat = stat()
    guard normalizedPath(ofFd: commonFd) == parts.commonDir, fstat(commonFd, &commonStat) == 0
    else { return nil }

    let worktreesFd = openat(commonFd, "worktrees", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard worktreesFd >= 0 else { return nil }
    defer { close(worktreesFd) }

    let wtGitFd = openat(
      worktreesFd, parts.worktreeName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard wtGitFd >= 0 else { return nil }
    defer { close(wtGitFd) }

    guard verifySameFile(fd: wtGitFd, path: normalizedGitDir),
      verifyCommonDirPointer(
        wtGitFd: wtGitFd,
        normalizedGitDir: normalizedGitDir,
        expectedCommonDir: parts.commonDir,
        commonStat: commonStat
      ),
      verifyGitDirBackPointer(
        wtGitFd: wtGitFd,
        normalizedGitDir: normalizedGitDir,
        worktreeRoot: worktreeRoot,
        dotGitStat: dotGitStat
      )
    else { return nil }

    return gitScope
  }

  private static func parseWorktreeGitDirLayout(
    _ normalizedGitDir: String
  ) -> (commonDir: String, worktreeName: String)? {
    let worktreeName = (normalizedGitDir as NSString).lastPathComponent
    guard !worktreeName.isEmpty, worktreeName != ".", worktreeName != "..",
      !worktreeName.contains("/")
    else { return nil }

    let worktreesDir = (normalizedGitDir as NSString).deletingLastPathComponent
    guard (worktreesDir as NSString).lastPathComponent == "worktrees" else { return nil }

    let commonDir = (worktreesDir as NSString).deletingLastPathComponent
    guard commonDir.hasPrefix("/"),
      (commonDir as NSString).appendingPathComponent("worktrees") == worktreesDir,
      (worktreesDir as NSString).appendingPathComponent(worktreeName) == normalizedGitDir
    else { return nil }
    return (commonDir, worktreeName)
  }

  private static func verifySameFile(fd: Int32, path: String) -> Bool {
    var fdStat = stat()
    var pathStat = stat()
    guard fstat(fd, &fdStat) == 0, stat(path, &pathStat) == 0 else { return false }
    return fdStat.st_dev == pathStat.st_dev && fdStat.st_ino == pathStat.st_ino
  }

  private static func verifyCommonDirPointer(
    wtGitFd: Int32,
    normalizedGitDir: String,
    expectedCommonDir: String,
    commonStat: stat
  ) -> Bool {
    guard
      let raw = GitWorktreeOperationProbe.readSmallRegularFile(dirFd: wtGitFd, name: "commondir"),
      let line = GitWorktreeOperationProbe.trimmedFirstLine(of: raw)
    else { return false }
    let joined =
      line.hasPrefix("/")
      ? (line as NSString).standardizingPath
      : ((normalizedGitDir as NSString).appendingPathComponent(line) as NSString).standardizingPath
    let resolved = HarnessRepositoryScope.canonicalizeMacOSPrefix(
      GitWorktreeRoot.normalizedPath(joined))
    guard resolved == expectedCommonDir else { return false }
    var resolvedStat = stat()
    guard stat(resolved, &resolvedStat) == 0 else { return false }
    return resolvedStat.st_dev == commonStat.st_dev && resolvedStat.st_ino == commonStat.st_ino
  }

  private static func verifyGitDirBackPointer(
    wtGitFd: Int32,
    normalizedGitDir: String,
    worktreeRoot: String,
    dotGitStat: stat
  ) -> Bool {
    guard
      let raw = GitWorktreeOperationProbe.readSmallRegularFile(dirFd: wtGitFd, name: "gitdir"),
      let line = GitWorktreeOperationProbe.trimmedFirstLine(of: raw),
      !line.hasSuffix("/")
    else { return false }
    let resolvedRaw =
      line.hasPrefix("/")
      ? (line as NSString).standardizingPath
      : ((normalizedGitDir as NSString).appendingPathComponent(line) as NSString).standardizingPath
    guard (resolvedRaw as NSString).lastPathComponent == ".git" else { return false }
    let parent = HarnessRepositoryScope.canonicalizeMacOSPrefix(
      GitWorktreeRoot.normalizedPath((resolvedRaw as NSString).deletingLastPathComponent))
    guard parent == worktreeRoot else { return false }
    var backStat = stat()
    guard lstat(resolvedRaw, &backStat) == 0 else { return false }
    return backStat.st_dev == dotGitStat.st_dev && backStat.st_ino == dotGitStat.st_ino
  }

  private static func normalizedPath(ofFd fd: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
    let raw = String(cString: buffer)
    return HarnessRepositoryScope.canonicalizeMacOSPrefix(GitWorktreeRoot.normalizedPath(raw))
  }
}
