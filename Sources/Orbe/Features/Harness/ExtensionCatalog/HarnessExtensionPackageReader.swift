import Darwin
import Foundation

/// 開いたパッケージ（またはコンテナ）ディレクトリ FD を境界とする 2 層読込器。FD の生存は `with...` クロージャ内に閉じる。
///
/// - リポジトリ層: サブディレクトリは `O_NOFOLLOW` の実ディレクトリに限り、内部ファイルは境界 FD からの
///   `resolveBeneath` で閉じ込める。
/// - ユーザー層: dotfiles のシンボリックリンク配置を追従する。設定ファイル内の相対パスは開いた FD のスタック上で
///   1 成分ずつ辿り、境界を越える `..` と絶対パスを拒否する。
struct HarnessExtensionPackageReader {
  enum Opened<Value> {
    case opened(Value)
    case absent
    case failed(HarnessFileConfinement.Failure)
  }

  struct File: Equatable, Sendable {
    let data: Data
    let path: String
  }

  /// 1 回の層読込で共有する予算。読込バイト数とパス解決の成分ステップ数のどちらかが負になった時点で尽きる。
  struct LayerBudget {
    static let maxBytes = 67_108_864
    static let maxResolutionSteps = 65_536

    var bytes = maxBytes
    var resolutionSteps = maxResolutionSteps

    var isExhausted: Bool { bytes < 0 || resolutionSteps < 0 }

    mutating func consumeResolutionSteps(_ count: Int) throws {
      resolutionSteps -= count
      guard resolutionSteps >= 0 else { throw HarnessFileConfinement.LayerBudgetExceeded() }
    }
  }

  let source: HarnessRoleSource
  let rootPath: String
  let fd: Int32

  private init(source: HarnessRoleSource, rootPath: String, fd: Int32) {
    self.source = source
    self.rootPath = rootPath
    self.fd = fd
  }

  static func withUserRoot<T>(_ url: URL, _ body: (Self) -> T) -> Opened<T> {
    guard let path = validatedUserRootPath(url) else { return .failed(.unreadable) }
    switch HarnessFileConfinement.openUserDirectory(path: path) {
    case .absent:
      return .absent
    case .failed(let failure):
      return .failed(failure)
    case .opened(let rootFd):
      defer { close(rootFd) }
      guard let resolved = canonicalResolvedPath(forFD: rootFd) else { return .failed(.unreadable) }
      return .opened(body(Self(source: .user, rootPath: resolved, fd: rootFd)))
    }
  }

  static func withRepositoryRoot<T>(
    _ target: HarnessRepositoryTarget, _ body: (Self) -> T
  ) -> Opened<T> {
    switch HarnessFileConfinement.openRepositoryRoot(path: target.worktreeRoot) {
    case .absent:
      return .absent
    case .failed(let failure):
      return .failed(failure)
    case .opened(let worktreeFd):
      defer { close(worktreeFd) }
      switch HarnessFileConfinement.openRepositorySubdirectory(parentFd: worktreeFd, name: ".orbe")
      {
      case .absent:
        return .absent
      case .failed(let failure):
        return .failed(failure)
      case .opened(let orbeFd):
        defer { close(orbeFd) }
        let path = joinedPath(target.worktreeRoot, ".orbe")
        return .opened(body(Self(source: .repository, rootPath: path, fd: orbeFd)))
      }
    }
  }

  static func joinedPath(_ base: String, _ name: String) -> String {
    (base as NSString).appendingPathComponent(name)
  }

  /// `/private/{tmp,var,etc}` を剥離し、末尾 `/`（`"/"` 除く）を除いた正準パス。
  static func canonicalizeResolvedPath(_ raw: String) -> String {
    var bytes = Array(HarnessRepositoryScope.canonicalizeMacOSPrefix(raw).utf8)
    while bytes.count > 1, bytes.last == 0x2F {
      bytes.removeLast()
    }
    return String(validating: bytes, as: UTF8.self) ?? raw
  }

  func childPath(_ name: String) -> String {
    Self.joinedPath(rootPath, name)
  }

  /// 直下のサブディレクトリを境界とする読込器を開く。名前は exact-case で照合する。
  func withSubdirectory<T>(_ name: String, _ body: (Self) -> T) -> Opened<T> {
    let outcome =
      source == .repository
      ? HarnessFileConfinement.openRepositorySubdirectory(parentFd: fd, name: name)
      : HarnessFileConfinement.openUserSubdirectory(parentFd: fd, name: name)
    switch outcome {
    case .absent:
      return .absent
    case .failed(let failure):
      return .failed(failure)
    case .opened(let childFd):
      defer { close(childFd) }
      let path: String
      switch source {
      case .repository:
        path = childPath(name)
      case .user:
        guard let resolved = Self.canonicalResolvedPath(forFD: childFd) else {
          return .failed(.unreadable)
        }
        path = resolved
      }
      return .opened(body(Self(source: source, rootPath: path, fd: childFd)))
    }
  }

  /// 境界配下の通常ファイルを 1 回読む。不在は `nil`。単一ファイル 1 MiB 超過を層予算超過より先に判定する。
  ///
  /// - Throws: `HarnessFileConfinement.Failure` または `HarnessFileConfinement.LayerBudgetExceeded`。
  func readOptionalFile(_ relativePath: String, budget: inout LayerBudget) throws -> File? {
    guard let fileFd = try openRegularFile(relativePath, budget: &budget) else { return nil }
    defer { close(fileFd) }
    guard let path = Self.canonicalResolvedPath(forFD: fileFd) else {
      throw HarnessFileConfinement.Failure.unreadable
    }
    var data = Data()
    try HarnessFileConfinement.readChunks(fd: fileFd) { buffer, count in
      budget.bytes -= count
      guard data.count + count <= HarnessFileConfinement.Limits.maxMarkdownBytes else {
        throw HarnessFileConfinement.Failure.fileTooLarge
      }
      guard budget.bytes >= 0 else { throw HarnessFileConfinement.LayerBudgetExceeded() }
      data.append(contentsOf: buffer[..<count])
    }
    return File(data: data, path: path)
  }

  static func canonicalResolvedPath(forFD fd: Int32) -> String? {
    HarnessPOSIXConfinement.resolvedPath(forFD: fd).map(canonicalizeResolvedPath)
  }

  private func openRegularFile(_ relativePath: String, budget: inout LayerBudget) throws -> Int32? {
    switch source {
    case .repository:
      return try openRepositoryRegularFile(relativePath, budget: &budget)
    case .user:
      return try openUserRegularFile(relativePath, budget: &budget)
    }
  }

  private func openRepositoryRegularFile(
    _ relativePath: String, budget: inout LayerBudget
  ) throws -> Int32? {
    let resolved: HarnessFileConfinement.ResolvedTarget
    do {
      resolved = try HarnessFileConfinement.resolveBeneath(
        boundaryFd: fd, target: relativePath, exactCase: true
      ) { try budget.consumeResolutionSteps(1) }
    } catch HarnessFileConfinement.Failure.notFound {
      return nil
    }
    switch resolved {
    case .regularFile(let fileFd, _, _, _):
      return fileFd
    case .directory(let dirFd, _, _):
      close(dirFd)
      throw HarnessFileConfinement.Failure.notARegularFile
    }
  }

  private func openUserRegularFile(
    _ relativePath: String, budget: inout LayerBudget
  ) throws -> Int32? {
    try withUserFinalParent(relativePath, budget: &budget) {
      try Self.openFollowingRegularFile(dirFd: $0, name: $1)
    }
  }

  /// ユーザー層の相対パスを開いた FD スタック上で 1 成分ずつ辿り、最終成分の親ディレクトリ FD と成分名を `body` へ
  /// 渡す。途中のディレクトリが不在なら `nil`。境界を越える `..` と絶対パスは `.symlinkEscape`、ディレクトリを指す
  /// パス（末尾 `/`・`.`・`..`）は `.notARegularFile`。
  func withUserFinalParent<T>(
    _ relativePath: String, budget: inout LayerBudget, _ body: (Int32, String) throws -> T?
  ) throws -> T? {
    let utf8 = relativePath.utf8
    guard !utf8.isEmpty, !utf8.contains(0),
      utf8.count < HarnessFileConfinement.Limits.maxSymlinkTargetBytes
    else { throw HarnessFileConfinement.Failure.symlinkTargetInvalid }
    guard utf8.first != 0x2F else { throw HarnessFileConfinement.Failure.symlinkEscape }
    let components = relativePath.unicodeScalars.split(separator: "/").map(String.init)
    try budget.consumeResolutionSteps(components.count)
    var stack: [Int32] = [fd]
    defer {
      for opened in stack.dropFirst() { close(opened) }
    }
    for component in components.dropLast() where component != "." {
      if component == ".." {
        guard stack.count > 1 else { throw HarnessFileConfinement.Failure.symlinkEscape }
        close(stack.removeLast())
        continue
      }
      guard stack.count < HarnessFileConfinement.Limits.maxDirectoryStackDepth else {
        throw HarnessFileConfinement.Failure.symlinkLoop
      }
      switch HarnessFileConfinement.openUserSubdirectory(
        parentFd: stack[stack.count - 1], name: component)
      {
      case .opened(let next):
        stack.append(next)
      case .absent:
        return nil
      case .failed(let failure):
        throw failure
      }
    }
    guard let last = components.last else { throw HarnessFileConfinement.Failure.notARegularFile }
    if last == "..", stack.count == 1 { throw HarnessFileConfinement.Failure.symlinkEscape }
    guard utf8.last != 0x2F, last != ".", last != ".." else {
      throw HarnessFileConfinement.Failure.notARegularFile
    }
    return try body(stack[stack.count - 1], last)
  }

  static func openFollowingRegularFile(dirFd: Int32, name: String) throws -> Int32? {
    var lst = stat()
    guard fstatat(dirFd, name, &lst, AT_SYMLINK_NOFOLLOW) == 0 else {
      if errno == ENOENT { return nil }
      throw HarnessFileConfinement.mapErrno(errno, whenSymlink: false)
    }
    guard try HarnessFileConfinement.hasExactDirectoryEntry(dirFd: dirFd, name: name, stat: lst)
    else { return nil }
    let wasSymlink = (lst.st_mode & S_IFMT) == S_IFLNK
    let fileFd = openat(dirFd, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fileFd >= 0 else {
      throw HarnessFileConfinement.mapErrno(errno, whenSymlink: wasSymlink)
    }
    var st = stat()
    guard fstat(fileFd, &st) == 0 else {
      close(fileFd)
      throw HarnessFileConfinement.Failure.unreadable
    }
    switch st.st_mode & S_IFMT {
    case S_IFREG:
      return fileFd
    case S_IFDIR:
      close(fileFd)
      throw HarnessFileConfinement.Failure.notARegularFile
    default:
      close(fileFd)
      throw HarnessFileConfinement.Failure.unsupportedFileType
    }
  }
}
