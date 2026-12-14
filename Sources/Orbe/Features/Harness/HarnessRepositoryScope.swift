import Darwin
import Foundation

/// リポジトリ信頼スコープの種別。`git`（正規化 `commonDir`）と `directory`（正規化 root）を分離し衝突を防ぐ。
enum HarnessRepositoryScopeKind: String, Codable, Equatable, Hashable, Sendable {
  case git
  case directory
}

/// 信頼記録のスコープキー。生成時にファイルシステム非依存の正準絶対パス不変条件を強制する。
/// SQLite `BINARY` 主キー照合と一致させるため、等価性とハッシュを生 UTF-8 バイト列で定義する。
struct HarnessRepositoryScope: Equatable, Hashable, Sendable {
  private static let forbiddenMacOSPrefixesBytes: [[UInt8]] = [
    Array("/private/tmp".utf8),
    Array("/private/var".utf8),
    Array("/private/etc".utf8),
  ]

  let kind: HarnessRepositoryScopeKind
  let path: String

  init?(kind: HarnessRepositoryScopeKind, path: String) {
    guard Self.isCanonicalScopePath(path) else { return nil }
    self.kind = kind
    self.path = path
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.kind == rhs.kind && lhs.path.utf8.elementsEqual(rhs.path.utf8)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(kind)
    hasher.combine(path.utf8.count)
    for byte in path.utf8 {
      hasher.combine(byte)
    }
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
    let utf8 = path.utf8
    guard utf8.first == 0x2F, !utf8.contains(0x00) else { return false }
    if utf8.count == 1 { return true }
    guard utf8.last != 0x2F, !matchesMacOSPrefix(utf8) else { return false }
    for component in utf8.dropFirst().split(separator: 0x2F, omittingEmptySubsequences: false) {
      if component.isEmpty
        || component.elementsEqual([0x2E])
        || component.elementsEqual([0x2E, 0x2E])
      {
        return false
      }
    }
    return true
  }

  fileprivate static func canonicalizeMacOSPrefix(_ path: String) -> String {
    let utf8 = path.utf8
    guard matchesMacOSPrefix(utf8) else { return path }
    return String(validating: utf8.dropFirst("/private".utf8.count), as: UTF8.self) ?? path
  }

  private static func matchesMacOSPrefix(_ utf8: String.UTF8View) -> Bool {
    for prefix in forbiddenMacOSPrefixesBytes where utf8.starts(with: prefix) {
      if utf8.count == prefix.count { return true }
      let afterPrefix = utf8.index(utf8.startIndex, offsetBy: prefix.count)
      if utf8[afterPrefix] == 0x2F { return true }
    }
    return false
  }
}

/// ハーネス層共通の同期リポジトリ解決結果。linked worktree は 3 点所有検証を通過した場合のみ `git` 扱いとする。
struct HarnessRepositoryTarget: Equatable, Hashable, Sendable {
  let worktreeRoot: String
  let scope: HarnessRepositoryScope

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.scope == rhs.scope && lhs.worktreeRoot.utf8.elementsEqual(rhs.worktreeRoot.utf8)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(scope)
    hasher.combine(worktreeRoot.utf8.count)
    for byte in worktreeRoot.utf8 {
      hasher.combine(byte)
    }
  }

  static func resolve(path: String) -> HarnessRepositoryTarget? {
    guard path.utf8.first == 0x2F, !path.utf8.contains(0x00) else { return nil }
    let normalized = (GitWorktreeRoot.normalizedPath(evenIfMissing: path) as NSString)
      .standardizingPath
    let located = GitWorktreeRoot.locate(cwd: normalized) ?? normalized
    let worktreeRoot = HarnessRepositoryScope.canonicalizeMacOSPrefix(located)
    guard let fallbackScope = HarnessRepositoryScope.directory(worktreeRoot) else { return nil }
    let fallback = HarnessRepositoryTarget(worktreeRoot: worktreeRoot, scope: fallbackScope)

    let dotGit = worktreeRoot.utf8.elementsEqual([0x2F]) ? "/.git" : "\(worktreeRoot)/.git"
    let dotGitFd = open(dotGit, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard dotGitFd >= 0 else { return fallback }
    defer { close(dotGitFd) }

    var dotGitStat = stat()
    guard fstat(dotGitFd, &dotGitStat) == 0 else { return fallback }
    guard let fdPath = normalizedPath(ofFd: dotGitFd),
      fdPath.utf8.elementsEqual(dotGit.utf8)
    else { return fallback }

    switch dotGitStat.st_mode & S_IFMT {
    case S_IFDIR:
      guard let scope = HarnessRepositoryScope.gitCommonDir(dotGit) else { return fallback }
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
    guard let commonFdPath = normalizedPath(ofFd: commonFd),
      commonFdPath.utf8.elementsEqual(parts.commonDir.utf8),
      fstat(commonFd, &commonStat) == 0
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
    let utf8 = normalizedGitDir.utf8
    guard let lastSlash = utf8.lastIndex(of: 0x2F) else { return nil }
    let worktreeNameBytes = utf8[utf8.index(after: lastSlash)...]
    guard !worktreeNameBytes.isEmpty,
      !worktreeNameBytes.elementsEqual([0x2E]),
      !worktreeNameBytes.elementsEqual([0x2E, 0x2E]),
      let worktreeName = String(validating: worktreeNameBytes, as: UTF8.self)
    else { return nil }

    let worktreesDirBytes = utf8[..<lastSlash]
    guard let secondSlash = worktreesDirBytes.lastIndex(of: 0x2F) else { return nil }
    let worktreesComponent = worktreesDirBytes[worktreesDirBytes.index(after: secondSlash)...]
    guard worktreesComponent.elementsEqual("worktrees".utf8) else { return nil }

    let commonDirBytes = worktreesDirBytes[..<secondSlash]
    let commonDir: String
    if commonDirBytes.isEmpty {
      commonDir = "/"
    } else {
      guard let decoded = String(validating: commonDirBytes, as: UTF8.self) else { return nil }
      commonDir = decoded
    }
    guard HarnessRepositoryScope.isCanonicalScopePath(commonDir) else { return nil }
    return (commonDir, worktreeName)
  }

  private static func resolvePointerPath(_ target: String, base: String) -> String {
    if target.utf8.first == 0x2F {
      return (target as NSString).standardizingPath
    }
    let joined = base.utf8.last == 0x2F ? base + target : base + "/" + target
    return (joined as NSString).standardizingPath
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
    let joined = resolvePointerPath(line, base: normalizedGitDir)
    let resolved = HarnessRepositoryScope.canonicalizeMacOSPrefix(
      GitWorktreeRoot.normalizedPath(joined))
    guard resolved.utf8.elementsEqual(expectedCommonDir.utf8) else { return false }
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
      line.utf8.last != 0x2F
    else { return false }
    let resolvedRaw = resolvePointerPath(line, base: normalizedGitDir)
    let resolvedUtf8 = resolvedRaw.utf8
    guard let lastSlash = resolvedUtf8.lastIndex(of: 0x2F),
      resolvedUtf8[resolvedUtf8.index(after: lastSlash)...].elementsEqual(".git".utf8)
    else { return false }
    let parentBytes = resolvedUtf8[..<lastSlash]
    let rawParent: String
    if parentBytes.isEmpty {
      rawParent = "/"
    } else {
      guard let decoded = String(validating: parentBytes, as: UTF8.self) else { return false }
      rawParent = decoded
    }
    let parent = HarnessRepositoryScope.canonicalizeMacOSPrefix(
      GitWorktreeRoot.normalizedPath(rawParent))
    guard parent.utf8.elementsEqual(worktreeRoot.utf8) else { return false }
    var backStat = stat()
    guard lstat(resolvedRaw, &backStat) == 0 else { return false }
    return backStat.st_dev == dotGitStat.st_dev && backStat.st_ino == dotGitStat.st_ino
  }

  private static func normalizedPath(ofFd fd: Int32) -> String? {
    var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(fd, F_GETPATH, &buffer) == 0,
      let nulIndex = buffer.firstIndex(of: 0),
      let raw = String(validating: buffer[..<nulIndex], as: UTF8.self)
    else { return nil }
    let canonical = HarnessRepositoryScope.canonicalizeMacOSPrefix(raw)
    return HarnessRepositoryScope.isCanonicalScopePath(canonical) ? canonical : nil
  }
}
