import Darwin
import Foundation

extension HarnessAdapterPersistence {
  static func openAdaptersRoot(_ root: RootLocation, createIfMissing: Bool) throws -> Int32? {
    let parentURL = root.url.deletingLastPathComponent()
    if root.checkParentHarnessDir {
      return try openProductionRoot(
        parentURL: parentURL, rootName: root.url.lastPathComponent,
        createIfMissing: createIfMissing)
    }
    if createIfMissing {
      do {
        try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
      } catch {
        throw HarnessAdapterError.ioFailure(
          "親ディレクトリを作成できません（\(error.localizedDescription)）")
      }
      if mkdir(root.url.path, 0o700) != 0, errno != EEXIST {
        throw HarnessAdapterError.ioFailure(
          "adapters ルートを作成できません（\(String(cString: strerror(errno)))）")
      }
    }
    let fd = Darwin.open(root.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if fd < 0 {
      return try handleRootOpenFailure(
        errno, label: "adapters ルート", createIfMissing: createIfMissing)
    }
    return fd
  }

  private static func openProductionRoot(
    parentURL: URL,
    rootName: String,
    createIfMissing: Bool
  ) throws -> Int32? {
    if createIfMissing, mkdir(parentURL.path, 0o700) != 0, errno != EEXIST {
      throw HarnessAdapterError.ioFailure(
        "harness ディレクトリを作成できません（\(String(cString: strerror(errno)))）")
    }
    let parentFD = Darwin.open(parentURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if parentFD < 0 {
      return try handleRootOpenFailure(
        errno, label: "harness ディレクトリ", createIfMissing: createIfMissing)
    }
    defer { Darwin.close(parentFD) }
    try verifyOpenedRootName(
      fd: parentFD,
      expected: parentURL.lastPathComponent,
      label: "harness ディレクトリ"
    )

    if createIfMissing, mkdirat(parentFD, rootName, 0o700) != 0, errno != EEXIST {
      throw HarnessAdapterError.ioFailure(
        "adapters ルートを作成できません（\(String(cString: strerror(errno)))）")
    }
    let rootFD = openat(parentFD, rootName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if rootFD < 0 {
      return try handleRootOpenFailure(
        errno, label: "adapters ルート", createIfMissing: createIfMissing)
    }
    do {
      try verifyOpenedRootName(fd: rootFD, expected: rootName, label: "adapters ルート")
    } catch {
      Darwin.close(rootFD)
      throw error
    }
    return rootFD
  }

  private static func verifyOpenedRootName(fd: Int32, expected: String, label: String) throws {
    guard let base = canonicalBasename(ofFD: fd) else {
      throw HarnessAdapterError.ioFailure("\(label)の実体パスを解決できません")
    }
    guard base.utf8.elementsEqual(expected.utf8) else {
      throw HarnessAdapterError.unsafeManagedPath("\(label)のディレクトリ名表記が正規名と一致しません")
    }
  }

  private static func handleRootOpenFailure(
    _ code: Int32,
    label: String,
    createIfMissing: Bool
  ) throws -> Int32? {
    if !createIfMissing, code == ENOENT { return nil }
    if code == ELOOP || code == ENOTDIR {
      throw HarnessAdapterError.unsafeManagedPath("\(label)が実ディレクトリではありません")
    }
    throw HarnessAdapterError.ioFailure(
      "\(label)を開けません（\(String(cString: strerror(code)))）")
  }

  static func openOptionalKindDir(rootFD: Int32, kind: HarnessAgentKind) throws -> Int32? {
    try openOptionalExactSubdir(
      parentFD: rootFD, name: kind.rawValue, label: kind.rawValue, openErrorPrefix: kind.rawValue)
  }

  static func openOptionalVersionsDir(kindFD: Int32, kind: HarnessAgentKind) throws -> Int32? {
    try openOptionalExactSubdir(
      parentFD: kindFD,
      name: versionsDirectoryName,
      label: "\(kind.rawValue)/\(versionsDirectoryName)",
      openErrorPrefix: "versions ディレクトリ"
    )
  }

  static func openOrCreateSubdir(parentFD: Int32, name: String) throws -> Int32 {
    if mkdirat(parentFD, name, 0o700) != 0, errno != EEXIST {
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(name) を作成できません（\(String(cString: strerror(errno)))）")
    }
    return try openExistingSubdir(parentFD: parentFD, name: name)
  }

  static func createExclusiveSubdir(parentFD: Int32, name: String) throws -> Int32 {
    guard mkdirat(parentFD, name, 0o700) == 0 else {
      throw HarnessAdapterError.ioFailure(
        "作業ディレクトリ \(name) を作成できません（\(String(cString: strerror(errno)))）")
    }
    return try openExistingSubdir(parentFD: parentFD, name: name)
  }

  static func openExistingSubdir(parentFD: Int32, name: String) throws -> Int32 {
    let fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else {
      if errno == ELOOP || errno == ENOTDIR {
        throw HarnessAdapterError.unsafeManagedPath("\(name) が実ディレクトリではありません")
      }
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(name) を開けません（\(String(cString: strerror(errno)))）")
    }
    guard let base = canonicalBasename(ofFD: fd) else {
      Darwin.close(fd)
      throw HarnessAdapterError.ioFailure("ディレクトリ \(name) の実体パスを解決できません")
    }
    guard base.utf8.elementsEqual(name.utf8) else {
      Darwin.close(fd)
      throw HarnessAdapterError.unsafeManagedPath("\(name) のディレクトリ名表記が正規名と一致しません")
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
  ) throws -> HarnessAdapterPathValidator.DirectoryID? {
    let display = label ?? name
    for _ in 0...maxExactNameRetries {
      var st = stat()
      if fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
        if errno == ENOENT { return nil }
        throw HarnessAdapterError.ioFailure(
          "\(display) の確認に失敗しました（\(String(cString: strerror(errno)))）")
      }
      guard (st.st_mode & S_IFMT) == S_IFDIR else {
        throw HarnessAdapterError.unsafeManagedPath("\(display) が実ディレクトリではありません")
      }
      let openedID = HarnessAdapterPathValidator.DirectoryID(st)
      let names = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: parentFD)
      if names.contains(where: { $0.utf8.elementsEqual(name.utf8) }) {
        return openedID
      }
      switch classifyExactNameMismatch(parentFD: parentFD, name: name, openedID: openedID) {
      case .absent:
        return nil
      case .retry:
        continue
      case .confirmedMismatch:
        throw HarnessAdapterError.unsafeManagedPath("\(display) のディレクトリ名表記が正規名と一致しません")
      case .ioFailure(let code):
        throw HarnessAdapterError.ioFailure(
          "\(display) の確認に失敗しました（\(String(cString: strerror(code)))）")
      }
    }
    throw HarnessAdapterError.ioFailure("\(display) の確認が並行更新により確定できませんでした")
  }

  static func openOptionalExactFile(parentFD: Int32, name: String) -> OpenedExactFile {
    for _ in 0...maxExactNameRetries {
      let fd = openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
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

  static func canonicalBasename(ofFD fd: Int32) -> String? {
    guard let path = HarnessAdapterPathValidator.canonicalPath(ofFD: fd) else { return nil }
    return HarnessAdapterPathValidator.splitSlashUTF8(path).last
  }

  private static func openOptionalExactSubdir(
    parentFD: Int32,
    name: String,
    label: String,
    openErrorPrefix: String
  ) throws -> Int32? {
    for _ in 0...maxExactNameRetries {
      let fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
      guard fd >= 0 else {
        let code = errno
        if code == ENOENT { return nil }
        if code == ELOOP || code == ENOTDIR {
          throw HarnessAdapterError.unsafeManagedPath("\(label) が実ディレクトリではありません")
        }
        throw HarnessAdapterError.ioFailure(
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
        throw HarnessAdapterError.ioFailure("\(label) の実体パスを解決できません")
      case .nameMismatch:
        Darwin.close(fd)
        throw HarnessAdapterError.unsafeManagedPath("\(label) のディレクトリ名表記が正規名と一致しません")
      case .ioFailure(let code):
        Darwin.close(fd)
        throw HarnessAdapterError.ioFailure(
          "\(label) の確認に失敗しました（\(String(cString: strerror(code)))）")
      }
    }
    throw HarnessAdapterError.ioFailure("\(label) の確認が並行更新により確定できませんでした")
  }

  /// 並行する退避→再作成を表記不一致・解決不能と区別するため、`fd` を閉じる前に inode を照合する。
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
    let openedID = HarnessAdapterPathValidator.DirectoryID(openedStat)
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
    openedID: HarnessAdapterPathValidator.DirectoryID
  ) -> ExactNameMismatchAction {
    var currentStat = stat()
    guard fstatat(parentFD, name, &currentStat, AT_SYMLINK_NOFOLLOW) == 0 else {
      return errno == ENOENT ? .absent : .ioFailure(errno)
    }
    return HarnessAdapterPathValidator.DirectoryID(currentStat) == openedID
      ? .confirmedMismatch : .retry
  }
}
