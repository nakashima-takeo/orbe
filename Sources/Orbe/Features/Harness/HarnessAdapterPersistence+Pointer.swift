import Darwin
import Foundation

extension HarnessAdapterPersistence {
  enum CurrentPointerLookup {
    case absent
    case present(HarnessAdapterCurrentPointer)
    case invalid(HarnessAdapterError)
  }

  struct UninstallState {
    let kind: HarnessAgentKind
    let hadCurrent: Bool
    let evictedCurrentTrash: String?
    let unexpected: [String]
  }

  static func isCurrentTempFile(_ name: String) -> Bool {
    let bytes = Array(name.utf8)
    let prefix = Array(".current-".utf8)
    let suffix = Array(".tmp".utf8)
    guard bytes.count == prefix.count + 36 + suffix.count,
      bytes.starts(with: prefix),
      bytes.suffix(suffix.count).elementsEqual(suffix),
      let mid = String(bytes: bytes[prefix.count..<(bytes.count - suffix.count)], encoding: .utf8)
    else { return false }
    return HarnessAdapterCurrentPointer.isCanonicalUUID(mid)
  }

  static func writeManifest(_ manifest: HarnessManagedAdapterManifest, to url: URL) throws {
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      let data = try encoder.encode(manifest)
      try data.write(to: url, options: .atomic)
    } catch {
      throw HarnessAdapterError.ioFailure(
        "manifest.json の書込に失敗しました（\(error.localizedDescription)）")
    }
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

    if createIfMissing, mkdirat(parentFD, rootName, 0o700) != 0, errno != EEXIST {
      throw HarnessAdapterError.ioFailure(
        "adapters ルートを作成できません（\(String(cString: strerror(errno)))）")
    }
    let rootFD = openat(parentFD, rootName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if rootFD < 0 {
      return try handleRootOpenFailure(
        errno, label: "adapters ルート", createIfMissing: createIfMissing)
    }
    return rootFD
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
    let fd = openat(rootFD, kind.rawValue, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else {
      let code = errno
      if code == ENOENT { return nil }
      if code == ELOOP || code == ENOTDIR {
        throw HarnessAdapterError.unsafeManagedPath("\(kind.rawValue) が実ディレクトリではありません")
      }
      throw HarnessAdapterError.ioFailure(
        "\(kind.rawValue) を開けません（\(String(cString: strerror(code)))）")
    }
    return fd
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
    return fd
  }

  static func assertOptionalRealSubdir(
    parentFD: Int32,
    name: String,
    label: String? = nil
  ) throws {
    var st = stat()
    let display = label ?? name
    if fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT { return }
      throw HarnessAdapterError.ioFailure(
        "\(display) の確認に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard (st.st_mode & S_IFMT) == S_IFDIR else {
      throw HarnessAdapterError.unsafeManagedPath("\(display) が実ディレクトリではありません")
    }
  }

  static func placeExclusiveGeneration(
    jobFD: Int32,
    versionsFD: Int32,
    generation: String
  ) throws {
    if renameatx_np(jobFD, installDirectoryName, versionsFD, generation, UInt32(RENAME_EXCL)) == 0 {
      return
    }
    if errno == ENOTSUP, renameat(jobFD, installDirectoryName, versionsFD, generation) == 0 {
      return
    }
    throw HarnessAdapterError.ioFailure(
      "世代 \(generation) の配置に失敗しました（\(String(cString: strerror(errno)))）")
  }

  static func readCurrentPointer(
    in kindFD: Int32,
    kind: HarnessAgentKind
  ) -> CurrentPointerLookup {
    let fd = openat(kindFD, currentPointerFileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else {
      let code = errno
      if code == ENOENT { return .absent }
      if code == ELOOP || code == ENOTDIR || code == EISDIR {
        return .invalid(.corruptManagedAdapter(kind, "current.json の種別が不正です"))
      }
      return .invalid(
        .ioFailure("current.json を開けません（\(String(cString: strerror(code)))）"))
    }
    defer { Darwin.close(fd) }

    let data: Data
    do {
      data = try HarnessAdapterPathValidator.readRegularFileFD(
        fd: fd, maxBytes: maxCurrentPointerBytes, label: currentPointerFileName)
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      return .invalid(error.mapToAdapterError { .corruptManagedAdapter(kind, $0) })
    } catch {
      return .invalid(.ioFailure(error.localizedDescription))
    }

    guard let pointer = try? JSONDecoder().decode(HarnessAdapterCurrentPointer.self, from: data)
    else {
      return .invalid(.corruptManagedAdapter(kind, "current.json の復号に失敗しました"))
    }
    guard pointer.isValid(for: kind) else {
      return .invalid(.corruptManagedAdapter(kind, "current.json の内容が不正です"))
    }
    return .present(pointer)
  }

  enum AbsentPointerClassification {
    case notInstalled
    case retry
    case corrupt(HarnessAdapterError)
  }

  static func isAllowedKindEntry(_ name: String, allowCurrentPointer: Bool) -> Bool {
    if allowCurrentPointer, name.utf8.elementsEqual(currentPointerFileName.utf8) {
      return true
    }
    return name.utf8.elementsEqual(versionsDirectoryName.utf8) || isCurrentTempFile(name)
  }

  static func hasOnlyAllowedKindEntries(in kindFD: Int32, allowCurrentPointer: Bool) -> Bool {
    guard let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD) else {
      return false
    }
    return names.allSatisfy { isAllowedKindEntry($0, allowCurrentPointer: allowCurrentPointer) }
  }

  static func classifyAbsentCurrentPointer(
    kindFD: Int32,
    kind: HarnessAgentKind
  ) -> AbsentPointerClassification {
    let names: [String]
    do {
      names = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD)
    } catch let error as HarnessAdapterError {
      return .corrupt(error)
    } catch {
      return .corrupt(.ioFailure(error.localizedDescription))
    }
    if names.contains(where: { $0.utf8.elementsEqual(currentPointerFileName.utf8) }) {
      return .retry
    }
    if names.contains(where: { !isAllowedKindEntry($0, allowCurrentPointer: false) }) {
      return .corrupt(.corruptManagedAdapter(kind, "current.json が不在ですが予期しないファイルが存在します"))
    }
    return .notInstalled
  }

  static func evictDirectoryCurrentPointerIfNeeded(
    kindFD: Int32,
    stagingFD: Int32,
    kind: HarnessAgentKind
  ) throws -> String? {
    var st = stat()
    if fstatat(kindFD, currentPointerFileName, &st, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT { return nil }
      throw HarnessAdapterError.ioFailure(
        "current.json の確認に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
    let trashName = "trash-\(kind.rawValue)-\(UUID().uuidString)"
    guard renameat(kindFD, currentPointerFileName, stagingFD, trashName) == 0 else {
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ状の current.json の退避に失敗しました（\(String(cString: strerror(errno)))）")
    }
    return trashName
  }

  static func writeCurrentPointerAtomic(
    in kindFD: Int32,
    stagingFD: Int32,
    kind: HarnessAgentKind,
    generation: String
  ) throws -> String? {
    let data = try encodeCurrentPointer(kind: kind, generation: generation)
    let tmpName = ".current-\(UUID().uuidString).tmp"
    try writeExclusiveTempFile(data, name: tmpName, in: kindFD)

    if renameat(kindFD, tmpName, kindFD, currentPointerFileName) == 0 {
      return nil
    }
    let firstErr = errno
    guard firstErr == EISDIR else {
      _ = unlinkat(kindFD, tmpName, 0)
      throw HarnessAdapterError.ioFailure(
        "current.json の置換に失敗しました（\(String(cString: strerror(firstErr)))）")
    }

    let evictedTrash: String?
    do {
      evictedTrash = try evictDirectoryCurrentPointerIfNeeded(
        kindFD: kindFD, stagingFD: stagingFD, kind: kind)
    } catch {
      _ = unlinkat(kindFD, tmpName, 0)
      throw error
    }
    guard renameat(kindFD, tmpName, kindFD, currentPointerFileName) == 0 else {
      let code = errno
      _ = unlinkat(kindFD, tmpName, 0)
      if let evictedTrash {
        _ = renameat(stagingFD, evictedTrash, kindFD, currentPointerFileName)
      }
      throw HarnessAdapterError.ioFailure(
        "current.json の置換に失敗しました（\(String(cString: strerror(code)))）")
    }
    return evictedTrash
  }

  private static func encodeCurrentPointer(
    kind: HarnessAgentKind,
    generation: String
  ) throws -> Data {
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      let pointer = HarnessAdapterCurrentPointer(
        schemaVersion: HarnessAdapterCurrentPointer.currentSchemaVersion,
        kind: kind,
        generation: generation
      )
      return try encoder.encode(pointer)
    } catch {
      throw HarnessAdapterError.ioFailure(
        "current.json の符号化に失敗しました（\(error.localizedDescription)）")
    }
  }

  private static func writeExclusiveTempFile(_ data: Data, name: String, in dirFD: Int32) throws {
    let fd = openat(dirFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      throw HarnessAdapterError.ioFailure(
        "current.json の一時ファイルを作成できません（\(String(cString: strerror(errno)))）")
    }
    do {
      try HarnessArchiveExtractor.writeAll(data, to: fd)
    } catch {
      Darwin.close(fd)
      _ = unlinkat(dirFD, name, 0)
      throw error
    }
    guard Darwin.close(fd) == 0 else {
      let code = errno
      _ = unlinkat(dirFD, name, 0)
      throw HarnessAdapterError.ioFailure(
        "current.json の一時ファイルのクローズに失敗しました（\(String(cString: strerror(code)))）")
    }
  }
}
