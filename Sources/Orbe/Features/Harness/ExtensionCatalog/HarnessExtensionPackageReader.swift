import Darwin
import Foundation

struct HarnessExtensionPackageReader {
  enum Opened<Value> {
    case opened(Value)
    case absent
    case failed(HarnessFileConfinement.Failure)
  }

  enum Confinement: Equatable, Sendable {
    case strict
    case followingLinks
  }

  struct File: Equatable, Sendable {
    let data: Data
    let path: String
    let id: HarnessPOSIXFileID
  }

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

  let source: HarnessExtensionSource
  let confinement: Confinement
  let rootPath: String
  let fd: Int32

  private init(
    source: HarnessExtensionSource, confinement: Confinement, rootPath: String, fd: Int32
  ) {
    self.source = source
    self.confinement = confinement
    self.rootPath = rootPath
    self.fd = fd
  }

  static func withUserRoot<T>(_ url: URL, _ body: (Self) -> T) -> Opened<T> {
    guard let path = validatedUserRootPath(url) else { return .failed(.unreadable) }
    switch HarnessFileConfinement.openFollowingDirectory(path: path) {
    case .absent:
      return .absent
    case .failed(let failure):
      return .failed(failure)
    case .opened(let rootFd):
      defer { close(rootFd) }
      guard let resolved = canonicalResolvedPath(forFD: rootFd) else { return .failed(.unreadable) }
      return .opened(
        body(Self(source: .user, confinement: .followingLinks, rootPath: resolved, fd: rootFd)))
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
      switch HarnessFileConfinement.openConfinedSubdirectory(parentFd: worktreeFd, name: ".orbe")
      {
      case .absent:
        return .absent
      case .failed(let failure):
        return .failed(failure)
      case .opened(let orbeFd):
        defer { close(orbeFd) }
        let path = joinedPath(target.worktreeRoot, ".orbe")
        return .opened(
          body(Self(source: .repository, confinement: .strict, rootPath: path, fd: orbeFd)))
      }
    }
  }

  static func joinedPath(_ base: String, _ name: String) -> String {
    (base as NSString).appendingPathComponent(name)
  }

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

  func withSubdirectory<T>(_ name: String, _ body: (Self) -> T) -> Opened<T> {
    withSubdirectory(name, confinement: confinement, body)
  }

  func withPluginRoot<T>(_ name: String, _ body: (Self) -> T) -> Opened<T> {
    withSubdirectory(name, confinement: .strict, body)
  }

  private func withSubdirectory<T>(
    _ name: String, confinement childConfinement: Confinement, _ body: (Self) -> T
  ) -> Opened<T> {
    let outcome =
      switch confinement {
      case .strict: HarnessFileConfinement.openConfinedSubdirectory(parentFd: fd, name: name)
      case .followingLinks:
        HarnessFileConfinement.openFollowingSubdirectory(parentFd: fd, name: name)
      }
    switch outcome {
    case .absent:
      return .absent
    case .failed(let failure):
      return .failed(failure)
    case .opened(let childFd):
      defer { close(childFd) }
      let path: String
      switch confinement {
      case .strict:
        path = childPath(name)
      case .followingLinks:
        guard let resolved = Self.canonicalResolvedPath(forFD: childFd) else {
          return .failed(.unreadable)
        }
        path = resolved
      }
      return .opened(
        body(Self(source: source, confinement: childConfinement, rootPath: path, fd: childFd)))
    }
  }

  func readOptionalFile(_ relativePath: String, budget: inout LayerBudget) throws -> File? {
    guard let fileFd = try openRegularFile(relativePath, budget: &budget) else { return nil }
    return try readFile(fileFd, budget: &budget)
  }

  func readOptionalDirectFile(_ name: String, budget: inout LayerBudget) throws -> File? {
    try budget.consumeResolutionSteps(1)
    if confinement == .followingLinks {
      guard let file = try Self.openFollowingRegularFile(dirFd: fd, name: name) else { return nil }
      return try readFile(file, budget: &budget)
    }
    var entry = stat()
    guard fstatat(fd, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 else {
      if errno == ENOENT { return nil }
      throw HarnessFileConfinement.mapErrno(errno, whenSymlink: false)
    }
    guard try HarnessFileConfinement.hasExactDirectoryEntry(dirFd: fd, name: name, stat: entry)
    else { return nil }
    if entry.st_mode & S_IFMT == S_IFLNK { throw HarnessFileConfinement.Failure.symlinkRejected }
    guard entry.st_mode & S_IFMT == S_IFREG else {
      throw HarnessFileConfinement.Failure.unsupportedFileType
    }
    let file = try HarnessFileConfinement.openVerifiedRegularFile(
      dirFd: fd, name: name, expected: entry)
    return try readFile(file, budget: &budget)
  }

  private func readFile(_ fileFd: Int32, budget: inout LayerBudget) throws -> File {
    defer { close(fileFd) }
    var info = stat()
    guard let path = Self.canonicalResolvedPath(forFD: fileFd), fstat(fileFd, &info) == 0 else {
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
    return File(data: data, path: path, id: HarnessPOSIXFileID(info))
  }

  static func canonicalResolvedPath(forFD fd: Int32) -> String? {
    HarnessPOSIXConfinement.resolvedPath(forFD: fd).map(canonicalizeResolvedPath)
  }

  private func openRegularFile(_ relativePath: String, budget: inout LayerBudget) throws -> Int32? {
    switch confinement {
    case .strict:
      switch try resolveBeneath(relativePath, budget: &budget) {
      case .regularFile(let fileFd, _, _, _):
        return fileFd
      case .directory(let dirFd, _, _):
        close(dirFd)
        throw HarnessFileConfinement.Failure.notARegularFile
      case nil:
        return nil
      }
    case .followingLinks:
      return try withFollowedFinalParent(relativePath, budget: &budget) {
        try Self.openFollowingRegularFile(dirFd: $0, name: $1)
      }
    }
  }

  func resolveBeneath(
    _ relativePath: String, budget: inout LayerBudget
  ) throws -> HarnessFileConfinement.ResolvedTarget? {
    do {
      return try HarnessFileConfinement.resolveBeneath(
        boundaryFd: fd, target: relativePath, exactCase: true
      ) { try budget.consumeResolutionSteps(1) }
    } catch HarnessFileConfinement.Failure.notFound {
      return nil
    }
  }

  func withFollowedFinalParent<T>(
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
      switch HarnessFileConfinement.openFollowingSubdirectory(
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

extension HarnessExtensionPackageReader {
  struct DeclaredTarget {
    let components: [String]
    let isDirectory: Bool
  }

  enum PathTarget<Value> {
    case directory(Value)
    case regularFile
  }

  func withDirectory<T>(
    _ path: [String], budget: inout LayerBudget, _ body: (Self, inout LayerBudget) -> T
  ) throws -> PathTarget<T> {
    guard !path.isEmpty else { return .directory(body(self, &budget)) }
    guard confinement == .strict else {
      try budget.consumeResolutionSteps(path.count)
      return .directory(try withFollowedDirectory(path[...]) { body($0, &budget) })
    }
    switch try resolveBeneath(path.joined(separator: "/"), budget: &budget) {
    case .directory(let directoryFd, _, _):
      defer { close(directoryFd) }
      guard let resolved = Self.canonicalResolvedPath(forFD: directoryFd) else {
        throw HarnessFileConfinement.Failure.unreadable
      }
      let directory = Self(
        source: source, confinement: confinement, rootPath: resolved, fd: directoryFd)
      return .directory(body(directory, &budget))
    case .regularFile(let fileFd, _, _, _):
      close(fileFd)
      return .regularFile
    case nil:
      throw HarnessFileConfinement.Failure.notFound
    }
  }

  private func withFollowedDirectory<T>(
    _ path: ArraySlice<String>, _ body: (Self) -> T
  ) throws -> T {
    guard let name = path.first else { return body(self) }
    let outcome = withSubdirectory(name) { child in
      Result { try child.withFollowedDirectory(path.dropFirst(), body) }
    }
    switch outcome {
    case .opened(let result): return try result.get()
    case .absent: throw HarnessFileConfinement.Failure.notFound
    case .failed(let failure): throw failure
    }
  }

  func locationPath(_ declared: String) -> String {
    guard let components = HarnessPackageLayout.relativeComponents(declared) else {
      return declared
    }
    return childPath(components.joined(separator: "/"))
  }

  func resolveDeclaredPath(
    _ relativePath: String, budget: inout LayerBudget
  ) throws -> DeclaredTarget? {
    let targetFd: Int32
    let isDirectory: Bool
    switch try resolveBeneath(relativePath, budget: &budget) {
    case .regularFile(let fileFd, _, _, _): (targetFd, isDirectory) = (fileFd, false)
    case .directory(let dirFd, _, _): (targetFd, isDirectory) = (dirFd, true)
    case nil: return nil
    }
    defer { close(targetFd) }
    guard let root = Self.canonicalResolvedPath(forFD: fd),
      let path = Self.canonicalResolvedPath(forFD: targetFd),
      path.utf8.starts(with: root.utf8)
    else { throw HarnessFileConfinement.Failure.unreadable }
    return DeclaredTarget(
      components: path.unicodeScalars.dropFirst(root.unicodeScalars.count).split(separator: "/")
        .map(String.init), isDirectory: isDirectory)
  }
}
