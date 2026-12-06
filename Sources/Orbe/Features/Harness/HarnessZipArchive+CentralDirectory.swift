import Darwin
import Foundation

extension HarnessZipArchive {
  private struct RawCDHeader {
    let hostOS: UInt16
    let flags: UInt16
    let method: UInt16
    let crc32: UInt32
    let comp32: UInt32
    let uncomp32: UInt32
    let nameLen: Int
    let extraLen: Int
    let commentLen: Int
    let diskStart16: UInt16
    let externalAttr: UInt32
    let lhOffset32: UInt32
  }

  static func parseCentralDirectory(
    fd: Int32,
    fileSize: UInt64,
    directory: DirectoryLocation,
    limits: Limits
  ) throws -> [Entry] {
    let cdEnd = directory.offset + directory.size
    var cursor = directory.offset
    var entries: [Entry] = []
    entries.reserveCapacity(Int(min(directory.totalEntries, 1_024)))
    var seenKind: [String: EntryKind] = [:]
    var symlinkKeys: Set<String> = []
    var declaredTotalUncompressed: UInt64 = 0

    for _ in 0..<directory.totalEntries {
      try Task.checkCancellation()
      let raw = try readCDHeader(fd: fd, fileSize: fileSize, cursor: &cursor, cdEnd: cdEnd)
      let nameBytes = try readCDSlice(
        fd: fd, fileSize: fileSize, length: raw.nameLen, cursor: &cursor, cdEnd: cdEnd)
      let extraBytes = try readCDSlice(
        fd: fd, fileSize: fileSize, length: raw.extraLen, cursor: &cursor, cdEnd: cdEnd)
      try skipCDSlice(length: raw.commentLen, cursor: &cursor, cdEnd: cdEnd)

      guard
        let entry = try buildEntry(
          raw: raw, nameBytes: nameBytes, extraBytes: extraBytes,
          cdOffset: directory.offset, limits: limits)
      else { continue }

      let (nextTotal, overflow) = declaredTotalUncompressed.addingReportingOverflow(
        entry.uncompressedSize)
      guard !overflow, nextTotal <= limits.maxTotalUncompressedBytes else {
        throw HarnessAdapterError.invalidArchive("ZIP 展開サイズ合計が上限を超えています")
      }
      declaredTotalUncompressed = nextTotal

      let folded = foldKey(entry.components)
      if let existing = seenKind[folded] {
        if existing == .directory, entry.kind == .directory { continue }
        throw HarnessAdapterError.invalidArchive(
          "ZIP 内に重複または種別衝突するパスがあります: \(entry.components.joined(separator: "/"))")
      }
      seenKind[folded] = entry.kind
      if entry.kind == .symlink { symlinkKeys.insert(folded) }
      entries.append(entry)
    }

    guard cursor == cdEnd else {
      throw HarnessAdapterError.invalidArchive("Central Directory に余剰データがあります")
    }
    try validateAncestorConflicts(entries: entries, seenKind: seenKind, symlinkKeys: symlinkKeys)
    return entries
  }

  private static func readCDHeader(
    fd: Int32,
    fileSize: UInt64,
    cursor: inout UInt64,
    cdEnd: UInt64
  ) throws -> RawCDHeader {
    let hdr = try readCDSlice(fd: fd, fileSize: fileSize, length: 46, cursor: &cursor, cdEnd: cdEnd)
    guard readUInt32LE(hdr, at: 0) == centralDirectorySignature else {
      throw HarnessAdapterError.invalidArchive("Central Directory シグネチャが不正です")
    }
    return RawCDHeader(
      hostOS: readUInt16LE(hdr, at: 4) >> 8,
      flags: readUInt16LE(hdr, at: 8),
      method: readUInt16LE(hdr, at: 10),
      crc32: readUInt32LE(hdr, at: 16),
      comp32: readUInt32LE(hdr, at: 20),
      uncomp32: readUInt32LE(hdr, at: 24),
      nameLen: Int(readUInt16LE(hdr, at: 28)),
      extraLen: Int(readUInt16LE(hdr, at: 30)),
      commentLen: Int(readUInt16LE(hdr, at: 32)),
      diskStart16: readUInt16LE(hdr, at: 34),
      externalAttr: readUInt32LE(hdr, at: 38),
      lhOffset32: readUInt32LE(hdr, at: 42)
    )
  }

  private static func buildEntry(
    raw: RawCDHeader,
    nameBytes: Data,
    extraBytes: Data,
    cdOffset: UInt64,
    limits: Limits
  ) throws -> Entry? {
    guard (raw.flags & 0x0001) == 0, (raw.flags & 0x0040) == 0 else {
      throw HarnessAdapterError.invalidArchive("暗号化 ZIP エントリは非対応です")
    }
    guard raw.method == 0 || raw.method == 8 else {
      throw HarnessAdapterError.invalidArchive("未対応の圧縮方式です（method=\(raw.method)）")
    }
    let sizes = try resolveZip64Extra(
      extraBytes, uncomp32: raw.uncomp32, comp32: raw.comp32,
      lhOffset32: raw.lhOffset32, diskStart16: raw.diskStart16)
    guard sizes.diskStart == 0, sizes.localHeaderOffset < cdOffset else {
      throw HarnessAdapterError.invalidArchive("ZIP エントリのオフセットまたはディスク番号が不正です")
    }
    guard sizes.uncompressedSize <= limits.maxEntryUncompressedBytes else {
      throw HarnessAdapterError.invalidArchive("単体エントリの展開サイズが上限を超えています")
    }
    if raw.method == 0, sizes.compressedSize != sizes.uncompressedSize {
      throw HarnessAdapterError.invalidArchive("STORE エントリの圧縮前・後サイズが一致しません")
    }
    guard !nameBytes.isEmpty, nameBytes.count <= limits.maxPathBytes,
      let fileName = String(bytes: nameBytes, encoding: .utf8)
    else {
      throw HarnessAdapterError.invalidArchive("ZIP エントリ名が空・長すぎ・または不正 UTF-8 です")
    }

    let classified = try classifyEntry(
      raw: raw, hasTrailingSlash: fileName.hasSuffix("/"),
      uncompressedSize: sizes.uncompressedSize, limits: limits)
    let components = try HarnessAdapterPathValidator.normalizeRelativePath(
      fileName,
      allowDirectoryMarker: classified.kind == .directory,
      maxBytes: limits.maxPathBytes,
      maxDepth: limits.maxPathDepth
    )
    if classified.kind == .directory, components.isEmpty { return nil }

    return Entry(
      rawNameBytes: nameBytes,
      components: components,
      kind: classified.kind,
      compressionMethod: raw.method,
      generalPurposeFlags: raw.flags,
      crc32: raw.crc32,
      compressedSize: sizes.compressedSize,
      uncompressedSize: sizes.uncompressedSize,
      localHeaderOffset: sizes.localHeaderOffset,
      posixPermissions: classified.permissions
    )
  }

  private static func classifyEntry(
    raw: RawCDHeader,
    hasTrailingSlash: Bool,
    uncompressedSize: UInt64,
    limits: Limits
  ) throws -> (kind: EntryKind, permissions: mode_t?) {
    if raw.hostOS == 3 || raw.hostOS == 19 {
      let posix = mode_t((raw.externalAttr >> 16) & 0xFFFF)
      let fileType = posix & S_IFMT
      switch fileType {
      case S_IFIFO, S_IFCHR, S_IFBLK, S_IFSOCK:
        throw HarnessAdapterError.invalidArchive("特殊ファイルエントリは許可されていません")
      case S_IFLNK:
        guard !hasTrailingSlash else {
          throw HarnessAdapterError.invalidArchive("末尾スラッシュ付きシンボリックリンクは不正です")
        }
        guard uncompressedSize >= 1, uncompressedSize <= UInt64(limits.maxSymlinkTargetBytes) else {
          throw HarnessAdapterError.invalidArchive("シンボリックリンク先のサイズが不正です")
        }
        return (.symlink, nil)
      case S_IFDIR:
        guard uncompressedSize == 0 else {
          throw HarnessAdapterError.invalidArchive("ディレクトリエントリのサイズが 0 ではありません")
        }
        return (.directory, nil)
      case S_IFREG, 0:
        if hasTrailingSlash {
          guard uncompressedSize == 0 else {
            throw HarnessAdapterError.invalidArchive("末尾スラッシュ付き通常ファイルにデータがあります")
          }
          return (.directory, nil)
        }
        return (.regularFile, posix == 0 ? nil : (posix & 0o777))
      default:
        throw HarnessAdapterError.invalidArchive("未知の POSIX ファイル種別です")
      }
    }

    if hasTrailingSlash || ((raw.externalAttr & 0x10) != 0 && uncompressedSize == 0) {
      guard uncompressedSize == 0 else {
        throw HarnessAdapterError.invalidArchive("ディレクトリエントリのサイズが 0 ではありません")
      }
      return (.directory, nil)
    }
    return (.regularFile, nil)
  }

  private static func validateAncestorConflicts(
    entries: [Entry],
    seenKind: [String: EntryKind],
    symlinkKeys: Set<String>
  ) throws {
    for entry in entries where entry.components.count > 1 {
      var prefix: [String] = []
      prefix.reserveCapacity(entry.components.count - 1)
      for comp in entry.components.dropLast() {
        prefix.append(comp.lowercased())
        let key = prefix.joined(separator: "/")
        if symlinkKeys.contains(key) {
          throw HarnessAdapterError.invalidArchive("シンボリックリンク配下へのエントリは禁止されています: \(key)")
        }
        if seenKind[key] == .regularFile {
          throw HarnessAdapterError.invalidArchive("ファイルと同名の親ディレクトリが衝突しています: \(key)")
        }
      }
    }
  }

  private static func foldKey(_ components: [String]) -> String {
    components.map { $0.lowercased() }.joined(separator: "/")
  }

  private static func readCDSlice(
    fd: Int32,
    fileSize: UInt64,
    length: Int,
    cursor: inout UInt64,
    cdEnd: UInt64
  ) throws -> Data {
    let (next, overflow) = cursor.addingReportingOverflow(UInt64(length))
    guard !overflow, next <= cdEnd else {
      throw HarnessAdapterError.invalidArchive("Central Directory レコードが境界外です")
    }
    let data = try preadExact(fd: fd, offset: cursor, count: length, fileSize: fileSize)
    cursor = next
    return data
  }

  private static func skipCDSlice(length: Int, cursor: inout UInt64, cdEnd: UInt64) throws {
    let (next, overflow) = cursor.addingReportingOverflow(UInt64(length))
    guard !overflow, next <= cdEnd else {
      throw HarnessAdapterError.invalidArchive("Central Directory コメントが境界外です")
    }
    cursor = next
  }
}
