import Darwin
import Foundation

extension HarnessAdapterPersistence {
  static func openAdaptersRoot(_ root: RootLocation, createIfMissing: Bool) throws -> Int32? {
    let parentURL = root.url.deletingLastPathComponent()
    if root.checkParentHarnessDir {
      return try openProductionRoot(
        parentPath: parentURL.path, rootName: root.url.lastPathComponent,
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

  static func openProductionRoot(
    parentPath: String,
    rootName: String,
    createIfMissing: Bool
  ) throws -> Int32? {
    if createIfMissing, mkdir(parentPath, 0o700) != 0, errno != EEXIST {
      throw HarnessAdapterError.ioFailure(
        "harness ディレクトリを作成できません（\(String(cString: strerror(errno)))）")
    }
    let parentFD = Darwin.open(parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if parentFD < 0 {
      return try handleRootOpenFailure(
        errno, label: "harness ディレクトリ", createIfMissing: createIfMissing)
    }
    defer { Darwin.close(parentFD) }
    try verifyOpenedRootName(
      fd: parentFD,
      expected: URL(fileURLWithPath: parentPath).lastPathComponent,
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

  static func handleRootOpenFailure(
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

  @discardableResult
  static func assertOptionalRealSubdir(
    parentFD: Int32,
    name: String,
    label: String? = nil
  ) throws -> HarnessAdapterPathValidator.DirectoryID? {
    var st = stat()
    let display = label ?? name
    if fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT { return nil }
      throw HarnessAdapterError.ioFailure(
        "\(display) の確認に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard (st.st_mode & S_IFMT) == S_IFDIR else {
      throw HarnessAdapterError.unsafeManagedPath("\(display) が実ディレクトリではありません")
    }
    let names = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: parentFD)
    if !names.contains(where: { $0.utf8.elementsEqual(name.utf8) }) {
      if isEntryAbsent(in: parentFD, name: name) { return nil }
      throw HarnessAdapterError.unsafeManagedPath("\(display) のディレクトリ名表記が正規名と一致しません")
    }
    return HarnessAdapterPathValidator.DirectoryID(st)
  }

  static func canonicalBasename(ofFD fd: Int32) -> String? {
    guard let path = HarnessAdapterPathValidator.canonicalPath(ofFD: fd) else { return nil }
    return HarnessAdapterPathValidator.splitSlashUTF8(path).last
  }

  static func isEntryAbsent(in parentFD: Int32, name: String) -> Bool {
    var st = stat()
    return fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
  }

  private static func openOptionalExactSubdir(
    parentFD: Int32,
    name: String,
    label: String,
    openErrorPrefix: String
  ) throws -> Int32? {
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
    guard let base = canonicalBasename(ofFD: fd) else {
      Darwin.close(fd)
      throw HarnessAdapterError.ioFailure("\(label) の実体パスを解決できません")
    }
    if !base.utf8.elementsEqual(name.utf8) {
      Darwin.close(fd)
      if isEntryAbsent(in: parentFD, name: name) { return nil }
      throw HarnessAdapterError.unsafeManagedPath("\(label) のディレクトリ名表記が正規名と一致しません")
    }
    return fd
  }
}
