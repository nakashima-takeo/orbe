import Darwin
import Foundation

enum HarnessManagedDirectory {
  enum Failure: Error, Equatable, Sendable {
    case unsafePath(String)
    case io(String)
    case cancelled
  }

  static func openRoot(_ url: URL, label: String, createIfMissing: Bool) throws -> Int32? {
    let parentURL = url.deletingLastPathComponent()
    let parentLabel = "\(parentURL.lastPathComponent) ディレクトリ"
    let name = url.lastPathComponent
    if createIfMissing, mkdir(parentURL.path, 0o700) != 0, errno != EEXIST {
      throw Failure.io("\(parentLabel)を作成できません（\(String(cString: strerror(errno)))）")
    }
    let parentFD = Darwin.open(parentURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if parentFD < 0 {
      return try handleRootOpenFailure(errno, label: parentLabel, createIfMissing: createIfMissing)
    }
    defer { Darwin.close(parentFD) }
    try verifyOpenedRootName(
      fd: parentFD, expected: parentURL.lastPathComponent, label: parentLabel)

    if createIfMissing, mkdirat(parentFD, name, 0o700) != 0, errno != EEXIST {
      throw Failure.io("\(label)を作成できません（\(String(cString: strerror(errno)))）")
    }
    let rootFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if rootFD < 0 {
      return try handleRootOpenFailure(errno, label: label, createIfMissing: createIfMissing)
    }
    do {
      try verifyOpenedRootName(fd: rootFD, expected: name, label: label)
    } catch {
      Darwin.close(rootFD)
      throw error
    }
    return rootFD
  }

  private static func verifyOpenedRootName(fd: Int32, expected: String, label: String) throws {
    guard let base = canonicalBasename(ofFD: fd) else {
      throw Failure.io("\(label)の実体パスを解決できません")
    }
    guard base.utf8.elementsEqual(expected.utf8) else {
      throw Failure.unsafePath("\(label)のディレクトリ名表記が正規名と一致しません")
    }
  }

  static func handleRootOpenFailure(
    _ code: Int32,
    label: String,
    createIfMissing: Bool
  ) throws -> Int32? {
    if !createIfMissing, code == ENOENT { return nil }
    if code == ELOOP || code == ENOTDIR {
      throw Failure.unsafePath("\(label)が実ディレクトリではありません")
    }
    throw Failure.io(
      "\(label)を開けません（\(String(cString: strerror(code)))）")
  }

  static func openOrCreateSubdir(parentFD: Int32, name: String) throws -> Int32 {
    if mkdirat(parentFD, name, 0o700) != 0, errno != EEXIST {
      throw Failure.io(
        "ディレクトリ \(name) を作成できません（\(String(cString: strerror(errno)))）")
    }
    return try openExistingSubdir(parentFD: parentFD, name: name)
  }

  static func createExclusiveSubdir(parentFD: Int32, name: String) throws -> Int32 {
    guard mkdirat(parentFD, name, 0o700) == 0 else {
      throw Failure.io(
        "作業ディレクトリ \(name) を作成できません（\(String(cString: strerror(errno)))）")
    }
    return try openExistingSubdir(parentFD: parentFD, name: name)
  }

  static func openExistingSubdir(parentFD: Int32, name: String) throws -> Int32 {
    let fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else {
      if errno == ELOOP || errno == ENOTDIR {
        throw Failure.unsafePath("\(name) が実ディレクトリではありません")
      }
      throw Failure.io(
        "ディレクトリ \(name) を開けません（\(String(cString: strerror(errno)))）")
    }
    guard let base = canonicalBasename(ofFD: fd) else {
      Darwin.close(fd)
      throw Failure.io("ディレクトリ \(name) の実体パスを解決できません")
    }
    guard base.utf8.elementsEqual(name.utf8) else {
      Darwin.close(fd)
      throw Failure.unsafePath("\(name) のディレクトリ名表記が正規名と一致しません")
    }
    return fd
  }

  enum OpenedExactFile {
    case opened(Int32)
    case absent
    case invalidType
    case nameMismatch
    case ioFailure(String)
  }

  private enum ExactNameMismatchAction {
    case absent
    case retry
    case confirmedMismatch
    case ioFailure(Int32)
  }

  private enum OpenedExactNameResult {
    case matched
    case absent
    case retry
    case unresolvedPath
    case nameMismatch
    case ioFailure(Int32)
  }

  private static let maxExactNameRetries = 2

  @discardableResult
  static func assertOptionalRealSubdir(
    parentFD: Int32,
    name: String,
    label: String? = nil
  ) throws -> HarnessPOSIXFileID? {
    let display = label ?? name
    for _ in 0...maxExactNameRetries {
      var st = stat()
      if fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
        if errno == ENOENT { return nil }
        throw Failure.io(
          "\(display) の確認に失敗しました（\(String(cString: strerror(errno)))）")
      }
      guard (st.st_mode & S_IFMT) == S_IFDIR else {
        throw Failure.unsafePath("\(display) が実ディレクトリではありません")
      }
      let openedID = HarnessPOSIXFileID(st)
      let names = try listNames(dirFD: parentFD)
      if names.contains(where: { $0.utf8.elementsEqual(name.utf8) }) {
        return openedID
      }
      switch classifyExactNameMismatch(parentFD: parentFD, name: name, openedID: openedID) {
      case .absent:
        return nil
      case .retry:
        continue
      case .confirmedMismatch:
        throw Failure.unsafePath("\(display) のディレクトリ名表記が正規名と一致しません")
      case .ioFailure(let code):
        throw Failure.io(
          "\(display) の確認に失敗しました（\(String(cString: strerror(code)))）")
      }
    }
    throw Failure.io("\(display) の確認が並行更新により確定できませんでした")
  }

  static func openOptionalExactFile(parentFD: Int32, name: String) -> OpenedExactFile {
    for _ in 0...maxExactNameRetries {
      let fd = openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      guard fd >= 0 else {
        let code = errno
        if code == ENOENT { return .absent }
        if code == ELOOP || code == ENOTDIR || code == EISDIR { return .invalidType }
        return .ioFailure("\(name) を開けません（\(String(cString: strerror(code)))）")
      }
      switch verifyOpenedFDExactName(fd: fd, parentFD: parentFD, name: name) {
      case .matched:
        return .opened(fd)
      case .absent:
        Darwin.close(fd)
        return .absent
      case .retry:
        Darwin.close(fd)
        continue
      case .unresolvedPath:
        Darwin.close(fd)
        return .ioFailure("\(name) の実体パスを解決できません")
      case .nameMismatch:
        Darwin.close(fd)
        return .nameMismatch
      case .ioFailure(let code):
        Darwin.close(fd)
        return .ioFailure("\(name) の確認に失敗しました（\(String(cString: strerror(code)))）")
      }
    }
    return .ioFailure("\(name) の確認が並行更新により確定できませんでした")
  }

  static func listNames(dirFD: Int32) throws -> [String] {
    do {
      return try HarnessPOSIXConfinement.listDirectoryNames(dirFD: dirFD)
    } catch let error as HarnessPOSIXConfinement.DirectoryListError {
      throw Failure.io(error.reason)
    }
  }

  static func canonicalBasename(ofFD fd: Int32) -> String? {
    guard let path = HarnessPOSIXConfinement.resolvedPath(forFD: fd) else { return nil }
    return HarnessAdapterPathValidator.splitSlashUTF8(path).last
  }

  static func openOptionalExactSubdir(
    parentFD: Int32,
    name: String,
    label: String,
    openErrorPrefix: String
  ) throws -> Int32? {
    for _ in 0...maxExactNameRetries {
      let fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else {
        let code = errno
        if code == ENOENT { return nil }
        if code == ELOOP || code == ENOTDIR {
          throw Failure.unsafePath("\(label) が実ディレクトリではありません")
        }
        throw Failure.io(
          "\(openErrorPrefix) を開けません（\(String(cString: strerror(code)))）")
      }
      switch verifyOpenedFDExactName(fd: fd, parentFD: parentFD, name: name) {
      case .matched:
        return fd
      case .absent:
        Darwin.close(fd)
        return nil
      case .retry:
        Darwin.close(fd)
        continue
      case .unresolvedPath:
        Darwin.close(fd)
        throw Failure.io("\(label) の実体パスを解決できません")
      case .nameMismatch:
        Darwin.close(fd)
        throw Failure.unsafePath("\(label) のディレクトリ名表記が正規名と一致しません")
      case .ioFailure(let code):
        Darwin.close(fd)
        throw Failure.io(
          "\(label) の確認に失敗しました（\(String(cString: strerror(code)))）")
      }
    }
    throw Failure.io("\(label) の確認が並行更新により確定できませんでした")
  }

  private static func verifyOpenedFDExactName(
    fd: Int32,
    parentFD: Int32,
    name: String
  ) -> OpenedExactNameResult {
    let base = canonicalBasename(ofFD: fd)
    if let base, base.utf8.elementsEqual(name.utf8) {
      return .matched
    }
    var openedStat = stat()
    guard fstat(fd, &openedStat) == 0 else {
      return .ioFailure(errno)
    }
    let openedID = HarnessPOSIXFileID(openedStat)
    switch classifyExactNameMismatch(parentFD: parentFD, name: name, openedID: openedID) {
    case .absent:
      return .absent
    case .retry:
      return .retry
    case .confirmedMismatch:
      return base == nil ? .unresolvedPath : .nameMismatch
    case .ioFailure(let code):
      return .ioFailure(code)
    }
  }

  private static func classifyExactNameMismatch(
    parentFD: Int32,
    name: String,
    openedID: HarnessPOSIXFileID
  ) -> ExactNameMismatchAction {
    var currentStat = stat()
    guard fstatat(parentFD, name, &currentStat, AT_SYMLINK_NOFOLLOW) == 0 else {
      return errno == ENOENT ? .absent : .ioFailure(errno)
    }
    return HarnessPOSIXFileID(currentStat) == openedID
      ? .confirmedMismatch : .retry
  }
}
