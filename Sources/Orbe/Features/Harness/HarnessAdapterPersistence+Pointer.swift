import Darwin
import Foundation

extension HarnessAdapterPersistence {
  enum CurrentPointerLookup {
    case absent
    case present(HarnessAdapterCurrentPointer)
    case invalid(HarnessAdapterError)
  }

  enum DSStoreCheck {
    case regularFile
    case absent
    case disallowed
    case ioFailure(String)
  }

  static func isCurrentTempFile(_ name: String) -> Bool {
    let bytes = Array(name.utf8)
    let prefix = Array(".current-".utf8)
    let suffix = Array(".tmp".utf8)
    guard bytes.count == prefix.count + 36 + suffix.count,
      bytes.starts(with: prefix),
      bytes.suffix(suffix.count).elementsEqual(suffix),
      let mid = String(
        validating: bytes[prefix.count..<(bytes.count - suffix.count)], as: UTF8.self)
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
    let fd: Int32
    switch openOptionalExactFile(parentFD: kindFD, name: currentPointerFileName) {
    case .opened(let opened):
      fd = opened
    case .absent:
      return .absent
    case .invalidType:
      return .invalid(.corruptManagedAdapter(kind, "current.json の種別が不正です"))
    case .nameMismatch:
      return .invalid(.corruptManagedAdapter(kind, "current.json のファイル名表記が正規名と一致しません"))
    case .ioFailure(let message):
      return .invalid(.ioFailure(message))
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

  static func inspectDSStore(in kindFD: Int32) -> DSStoreCheck {
    var st = stat()
    guard fstatat(kindFD, dsStoreFileName, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      let code = errno
      if code == ENOENT { return .absent }
      return .ioFailure(".DS_Store の確認に失敗しました（\(String(cString: strerror(code)))）")
    }
    return (st.st_mode & S_IFMT) == S_IFREG ? .regularFile : .disallowed
  }

  static func validateAllowedKindEntries(
    in kindFD: Int32,
    kind: HarnessAgentKind
  ) -> HarnessAdapterError? {
    let names: [String]
    do {
      names = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD)
    } catch let error as HarnessAdapterError {
      return error
    } catch {
      return .ioFailure(error.localizedDescription)
    }
    for name in names {
      if let error = checkKindEntry(
        name, in: kindFD, allowCurrentPointer: true, kind: kind,
        unexpectedMessage: "管理導入先に予期しないファイルが存在します")
      {
        return error
      }
    }
    return nil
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
    for name in names {
      if let error = checkKindEntry(
        name, in: kindFD, allowCurrentPointer: false, kind: kind,
        unexpectedMessage: "current.json が不在ですが予期しないファイルが存在します")
      {
        return .corrupt(error)
      }
    }
    return .notInstalled
  }

  private static func checkKindEntry(
    _ name: String,
    in kindFD: Int32,
    allowCurrentPointer: Bool,
    kind: HarnessAgentKind,
    unexpectedMessage: String
  ) -> HarnessAdapterError? {
    if allowCurrentPointer, name.utf8.elementsEqual(currentPointerFileName.utf8) { return nil }
    if name.utf8.elementsEqual(versionsDirectoryName.utf8) || isCurrentTempFile(name) { return nil }
    if name.utf8.elementsEqual(dsStoreFileName.utf8) {
      switch inspectDSStore(in: kindFD) {
      case .regularFile, .absent: return nil
      case .disallowed: return .corruptManagedAdapter(kind, unexpectedMessage)
      case .ioFailure(let detail): return .ioFailure(detail)
      }
    }
    return .corruptManagedAdapter(kind, unexpectedMessage)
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

  static func replaceCurrentPointerAtomic(
    in kindFD: Int32,
    stagingFD: Int32,
    kind: HarnessAgentKind,
    generation: String
  ) throws -> (evictedTrash: String?, pointerID: HarnessAdapterPathValidator.DirectoryID) {
    let data = try encodeCurrentPointer(kind: kind, generation: generation)
    let tmpName = ".current-\(UUID().uuidString).tmp"
    let newID = try writeExclusiveTempFile(data, name: tmpName, in: kindFD)

    if renameat(kindFD, tmpName, kindFD, currentPointerFileName) == 0 {
      return (nil, newID)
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
    return (evictedTrash, newID)
  }

  /// `renameat` 後の実名を確認し、case-insensitive APFS で旧表記（Unicode 畳み込み含む）が
  /// 残った場合は新品一時ファイルの一意 `DirectoryID` で特定して正規名へ 1 回リネームする。
  static func normalizePlacedCurrentPointerCase(
    in kindFD: Int32,
    expectedID: HarnessAdapterPathValidator.DirectoryID
  ) throws {
    let names = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD)
    if names.contains(where: { $0.utf8.elementsEqual(currentPointerFileName.utf8) }) {
      return
    }
    var matches: [String] = []
    for name in names {
      var st = stat()
      guard fstatat(kindFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
      if HarnessAdapterPathValidator.DirectoryID(st) == expectedID {
        matches.append(name)
      }
    }
    guard matches.count == 1, let actualName = matches.first else {
      throw HarnessAdapterError.ioFailure(
        "current.json のファイル名正規化対象を一意に特定できません（一致件数: \(matches.count)）")
    }
    guard renameat(kindFD, actualName, kindFD, currentPointerFileName) == 0 else {
      throw HarnessAdapterError.ioFailure(
        "current.json のファイル名正規化に失敗しました（\(String(cString: strerror(errno)))）")
    }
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

  private static func writeExclusiveTempFile(
    _ data: Data,
    name: String,
    in dirFD: Int32
  ) throws -> HarnessAdapterPathValidator.DirectoryID {
    let fd = openat(dirFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      throw HarnessAdapterError.ioFailure(
        "current.json の一時ファイルを作成できません（\(String(cString: strerror(errno)))）")
    }
    let fileID: HarnessAdapterPathValidator.DirectoryID
    do {
      try HarnessArchiveExtractor.writeAll(data, to: fd)
      var st = stat()
      guard fstat(fd, &st) == 0 else {
        throw HarnessAdapterError.ioFailure(
          "current.json の一時ファイルの属性取得に失敗しました（\(String(cString: strerror(errno)))）")
      }
      fileID = HarnessAdapterPathValidator.DirectoryID(st)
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
    return fileID
  }
}
