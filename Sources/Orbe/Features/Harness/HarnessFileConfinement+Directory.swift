import Darwin
import Foundation

extension HarnessFileConfinement.ResolvedTarget {
  var stat: Darwin.stat {
    switch self {
    case .regularFile(_, _, let st), .directory(_, _, let st): st
    }
  }
}

extension HarnessFileConfinement {
  private enum EntryNameLookup {
    case exact([UInt8])
    case notFound
    case fallback(requireExactBytes: Bool)
  }

  private struct DecodedExactFixedAttrs {
    var nameRefOffset: Int?
    var device: dev_t?
    var fileId: UInt64?
    var mountStatus: UInt32?
    var linkCount: UInt32?
    var fixedEnd = 0
  }

  private struct EntryScanRequest {
    let dirFd: Int32
    let name: String
    let expected: [UInt8]
    let targetId: FileId
    let isDirectory: Bool
    let maxEntries: Int
    let overflowFailure: Failure
  }

  private static let apfsFsTypeBytes: [UInt8] = [0x61, 0x70, 0x66, 0x73]
  private static let attrHeaderBytes =
    MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size
  private static let exactAttrFixedMaxBytes =
    attrHeaderBytes + MemoryLayout<attrreference_t>.size + MemoryLayout<dev_t>.size
    + MemoryLayout<UInt64>.size + MemoryLayout<UInt32>.size * 2
  private static let exactAttrBufferWordCount = (exactAttrFixedMaxBytes + Int(MAXPATHLEN) + 7) / 4

  /// `f_offset` を共有しない独立したディレクトリ FD を複製する。
  static func cloneDirectoryFd(_ dirFd: Int32) throws -> Int32 {
    let fd = openat(dirFd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { throw mapErrno(errno, whenSymlink: false) }
    return fd
  }

  static func duplicateAndOpenDir(_ dirFd: Int32) throws -> UnsafeMutablePointer<DIR> {
    let clonedFd = try cloneDirectoryFd(dirFd)
    guard let dir = fdopendir(clonedFd) else {
      let code = errno
      close(clonedFd)
      throw mapErrno(code, whenSymlink: false)
    }
    return dir
  }

  /// `openat` 済みのディレクトリ FD が期待する生バイト名のままか `fgetattrlist` で再確認する。
  /// 不一致・エラー時は FD を閉じて対応する結果を返し、一致・非対応時は `.opened(fd)` を返す。
  static func finalizeOpenedRepositoryDirectory(
    fd: Int32, expectedName: String
  ) -> DirectoryOpenOutcome {
    do {
      switch try openedEntryNameBytes(fd: fd) {
      case .exact(let actual):
        guard actual == Array(expectedName.utf8) else {
          close(fd)
          return .absent
        }
        return .opened(fd)
      case .notFound:
        close(fd)
        return .absent
      case .fallback:
        return .opened(fd)
      }
    } catch let failure as Failure {
      close(fd)
      return .failed(failure)
    } catch {
      close(fd)
      return .failed(.unreadable)
    }
  }

  static func hasExactDirectoryEntry(dirFd: Int32, name: String, stat st: stat) throws -> Bool {
    let expected = Array(name.utf8)
    switch try exactEntryNameBytes(dirFd: dirFd, name: name, stat: st) {
    case .exact(let actual):
      return actual == expected
    case .notFound:
      return false
    case .fallback:
      return try scanDirectoryEntries(
        dirFd: dirFd, maxEntries: Limits.maxExactCaseScanEntries, overflowFailure: .unreadable
      ) { $0 == expected ? true : nil } ?? false
    }
  }

  /// symlink 解決トレース用にエントリのオンディスク実名バイト列を一意に確定する。
  static func resolveActualEntryNameBytes(
    dirFd: Int32, name: String, stat st: stat, maxEntries: Int,
    overflowFailure: Failure = .skillTooManyEntries
  ) throws -> [UInt8] {
    let isDirectory = (st.st_mode & S_IFMT) == S_IFDIR
    switch try exactEntryNameBytes(dirFd: dirFd, name: name, stat: st) {
    case .exact(let actual):
      return actual
    case .notFound:
      throw Failure.unreadable
    case .fallback(let requireExactBytes):
      let request = EntryScanRequest(
        dirFd: dirFd, name: name, expected: Array(name.utf8), targetId: FileId(st),
        isDirectory: isDirectory, maxEntries: maxEntries, overflowFailure: overflowFailure)
      return try scanEntryNameBytes(request, requireExactBytes: requireExactBytes)
    }
  }

  static func nextDirectoryEntryBytes(_ dir: UnsafeMutablePointer<DIR>) throws -> [UInt8]? {
    errno = 0
    guard let entry = readdir(dir) else {
      if errno != 0 { throw Failure.unreadable }
      return nil
    }
    return direntNameBytes(entry)
  }

  static func isDotOrDotDot(_ bytes: [UInt8]) -> Bool {
    (bytes.count == 1 && bytes[0] == 0x2E)
      || (bytes.count == 2 && bytes[0] == 0x2E && bytes[1] == 0x2E)
  }

  /// `getattrlistat` で実名・`FileId`・リンク数／マウント状態を同時取得し、オンディスク生バイト名を返す。
  /// 非ディレクトリのハードリンク、マウントポイント、非 APFS ボリュームでは `.fallback` を返す。
  private static func exactEntryNameBytes(
    dirFd: Int32, name: String, stat st: stat
  ) throws -> EntryNameLookup {
    let isDirectory = (st.st_mode & S_IFMT) == S_IFDIR
    if !isDirectory, st.st_nlink > 1 { return .fallback(requireExactBytes: true) }
    guard volumeSupportsNativeCommonName(fd: dirFd) else {
      return .fallback(requireExactBytes: false)
    }
    var attrs = attrlist()
    attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    attrs.commonattr =
      attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
      | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_FILEID)
    if isDirectory {
      attrs.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
    } else {
      attrs.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT)
    }
    var words = [UInt32](repeating: 0, count: exactAttrBufferWordCount)
    let status = words.withUnsafeMutableBytes { raw in
      getattrlistat(
        dirFd, name, &attrs, raw.baseAddress, raw.count,
        UInt(FSOPT_NOFOLLOW | FSOPT_REPORT_FULLSIZE))
    }
    guard status == 0 else { return try mapAttrError(errno) }
    return try words.withUnsafeBytes {
      try decodeExactEntryAttrs($0, expectedId: FileId(st), isDirectory: isDirectory)
    }
  }

  private static func openedEntryNameBytes(fd: Int32) throws -> EntryNameLookup {
    guard volumeSupportsNativeCommonName(fd: fd) else {
      return .fallback(requireExactBytes: false)
    }
    var attrs = attrlist()
    attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    attrs.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
    attrs.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
    var words = [UInt32](repeating: 0, count: exactAttrBufferWordCount)
    let status = words.withUnsafeMutableBytes { raw in
      fgetattrlist(fd, &attrs, raw.baseAddress, raw.count, UInt32(FSOPT_REPORT_FULLSIZE))
    }
    guard status == 0 else { return try mapAttrError(errno) }
    return words.withUnsafeBytes { decodeOpenedEntryName($0) }
  }

  /// VFS namecache 合成や要求名保持 FS を避けるため、`va_name` がオンディスク実名を返す APFS のみ許可する。
  private static func volumeSupportsNativeCommonName(fd: Int32) -> Bool {
    var sfs = statfs()
    guard fstatfs(fd, &sfs) == 0 else { return false }
    return withUnsafeBytes(of: sfs.f_fstypename) { raw in
      let end = raw.firstIndex(of: 0) ?? raw.count
      return raw[..<end].elementsEqual(apfsFsTypeBytes)
    }
  }

  private static func mapAttrError(_ errnoCode: Int32) throws -> EntryNameLookup {
    switch errnoCode {
    case ENOENT: .notFound
    case ENOTSUP, EOPNOTSUPP, EINVAL: .fallback(requireExactBytes: false)
    default: throw mapErrno(errnoCode, whenSymlink: false)
    }
  }

  private static func decodeAttrHeader(
    _ raw: UnsafeRawBufferPointer, minimumLength: Int
  ) -> (totalLength: Int, returned: attribute_set_t)? {
    guard raw.count >= minimumLength else { return nil }
    let totalLength = Int(raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
    guard totalLength >= minimumLength, totalLength <= raw.count else { return nil }
    let returned = raw.loadUnaligned(
      fromByteOffset: MemoryLayout<UInt32>.size, as: attribute_set_t.self)
    guard (returned.commonattr & attrgroup_t(ATTR_CMN_RETURNED_ATTRS)) != 0 else { return nil }
    return (totalLength, returned)
  }

  private static func decodeOpenedEntryName(_ raw: UnsafeRawBufferPointer) -> EntryNameLookup {
    let mountStatusOffset = attrHeaderBytes + MemoryLayout<attrreference_t>.size
    let fixedEnd = mountStatusOffset + MemoryLayout<UInt32>.size
    guard let header = decodeAttrHeader(raw, minimumLength: fixedEnd),
      (header.returned.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0,
      (header.returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS)) != 0
    else { return .fallback(requireExactBytes: false) }
    let mountStatus = raw.loadUnaligned(fromByteOffset: mountStatusOffset, as: UInt32.self)
    guard (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) == 0,
      let bytes = decodeAttrCommonName(
        in: raw, refOffset: attrHeaderBytes, fixedEnd: fixedEnd, totalLength: header.totalLength)
    else { return .fallback(requireExactBytes: false) }
    return .exact(bytes)
  }

  private static func decodeExactEntryAttrs(
    _ raw: UnsafeRawBufferPointer, expectedId: FileId, isDirectory: Bool
  ) throws -> EntryNameLookup {
    guard let header = decodeAttrHeader(raw, minimumLength: attrHeaderBytes),
      let parsed = parseExactFixedAttrs(
        raw, returned: header.returned, totalLength: header.totalLength),
      let device = parsed.device, let fileId = parsed.fileId
    else { return .fallback(requireExactBytes: false) }
    guard device == expectedId.device, fileId == UInt64(expectedId.inode) else {
      throw Failure.unreadable
    }
    if isDirectory {
      guard let mountStatus = parsed.mountStatus,
        (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) == 0
      else { return .fallback(requireExactBytes: false) }
    } else {
      guard let linkCount = parsed.linkCount else { return .fallback(requireExactBytes: false) }
      if linkCount != 1 { return .fallback(requireExactBytes: true) }
    }
    guard let nameRefOffset = parsed.nameRefOffset,
      let bytes = decodeAttrCommonName(
        in: raw, refOffset: nameRefOffset, fixedEnd: parsed.fixedEnd,
        totalLength: header.totalLength)
    else { return .fallback(requireExactBytes: false) }
    return .exact(bytes)
  }

  private static func parseExactFixedAttrs(
    _ raw: UnsafeRawBufferPointer, returned: attribute_set_t, totalLength: Int
  ) -> DecodedExactFixedAttrs? {
    var cursor = attrHeaderBytes
    var result = DecodedExactFixedAttrs()
    if (returned.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
      let size = MemoryLayout<attrreference_t>.size
      guard size <= totalLength - cursor else { return nil }
      result.nameRefOffset = cursor
      cursor += size
    }
    if (returned.commonattr & attrgroup_t(ATTR_CMN_DEVID)) != 0 {
      guard let value = readAttr(raw, cursor: &cursor, limit: totalLength, as: dev_t.self)
      else { return nil }
      result.device = value
    }
    if (returned.commonattr & attrgroup_t(ATTR_CMN_FILEID)) != 0 {
      guard let value = readAttr(raw, cursor: &cursor, limit: totalLength, as: UInt64.self)
      else { return nil }
      result.fileId = value
    }
    if (returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS)) != 0 {
      guard let value = readAttr(raw, cursor: &cursor, limit: totalLength, as: UInt32.self)
      else { return nil }
      result.mountStatus = value
    }
    if (returned.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT)) != 0 {
      guard let value = readAttr(raw, cursor: &cursor, limit: totalLength, as: UInt32.self)
      else { return nil }
      result.linkCount = value
    }
    result.fixedEnd = cursor
    return result
  }

  private static func readAttr<T>(
    _ raw: UnsafeRawBufferPointer, cursor: inout Int, limit: Int, as type: T.Type
  ) -> T? {
    let size = MemoryLayout<T>.size
    guard size <= limit - cursor else { return nil }
    let value = raw.loadUnaligned(fromByteOffset: cursor, as: type)
    cursor += size
    return value
  }

  private static func decodeAttrCommonName(
    in raw: UnsafeRawBufferPointer, refOffset: Int, fixedEnd: Int, totalLength: Int
  ) -> [UInt8]? {
    let ref = raw.loadUnaligned(fromByteOffset: refOffset, as: attrreference_t.self)
    let dataOffset = Int(ref.attr_dataoffset)
    let dataLength = Int(ref.attr_length)
    guard dataOffset >= MemoryLayout<attrreference_t>.size, dataLength >= 2 else { return nil }
    let start = refOffset + dataOffset
    guard start >= fixedEnd, start <= totalLength, dataLength <= totalLength - start else {
      return nil
    }
    let end = start + dataLength
    guard raw[end - 1] == 0 else { return nil }
    let bytes = Array(raw[start..<(end - 1)])
    guard !bytes.contains(0), !bytes.contains(0x2F) else { return nil }
    return bytes
  }

  private static func scanDirectoryEntries<T>(
    dirFd: Int32, maxEntries: Int, overflowFailure: Failure, body: ([UInt8]) throws -> T?
  ) throws -> T? {
    let dir = try duplicateAndOpenDir(dirFd)
    defer { closedir(dir) }
    var count = 0
    while let bytes = try nextDirectoryEntryBytes(dir) {
      if isDotOrDotDot(bytes) { continue }
      count += 1
      guard count <= maxEntries else { throw overflowFailure }
      if let found = try body(bytes) { return found }
    }
    return nil
  }

  private static func scanEntryNameBytes(
    _ req: EntryScanRequest, requireExactBytes: Bool
  ) throws -> [UInt8] {
    var matchedById: [UInt8]?
    let exact = try scanDirectoryEntries(
      dirFd: req.dirFd, maxEntries: req.maxEntries, overflowFailure: req.overflowFailure
    ) { bytes -> [UInt8]? in
      if bytes == req.expected {
        try verifyEntryFileId(
          dirFd: req.dirFd, name: req.name, expectedId: req.targetId, requireSingleLink: false)
        return bytes
      }
      guard !requireExactBytes else { return nil }
      if try entryMatchesFileId(dirFd: req.dirFd, nameBytes: bytes, targetId: req.targetId) {
        guard matchedById == nil else { throw Failure.unreadable }
        matchedById = bytes
      }
      return nil
    }
    if let exact { return exact }
    guard !requireExactBytes, let actual = matchedById else { throw Failure.unreadable }
    try verifyEntryFileId(
      dirFd: req.dirFd, name: req.name, expectedId: req.targetId,
      requireSingleLink: !req.isDirectory)
    return actual
  }

  private static func verifyEntryFileId(
    dirFd: Int32, name: String, expectedId: FileId, requireSingleLink: Bool
  ) throws {
    var entryStat = stat()
    guard fstatat(dirFd, name, &entryStat, AT_SYMLINK_NOFOLLOW) == 0,
      FileId(entryStat) == expectedId,
      !requireSingleLink || entryStat.st_nlink == 1
    else { throw Failure.unreadable }
  }

  private static func entryMatchesFileId(
    dirFd: Int32, nameBytes: [UInt8], targetId: FileId
  ) throws -> Bool {
    guard !nameBytes.contains(0), !nameBytes.contains(0x2F),
      let entryName = String(validating: nameBytes, as: UTF8.self)
    else { return false }
    var entryStat = stat()
    guard fstatat(dirFd, entryName, &entryStat, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw Failure.unreadable
    }
    return FileId(entryStat) == targetId
  }

  private static func direntNameBytes(_ entry: UnsafePointer<dirent>) -> [UInt8] {
    guard let offset = MemoryLayout<dirent>.offset(of: \.d_name) else { return [] }
    let bounded = max(0, min(Int(entry.pointee.d_namlen), Int(entry.pointee.d_reclen) - offset))
    let raw = UnsafeRawBufferPointer(
      start: UnsafeRawPointer(entry).advanced(by: offset), count: bounded)
    let end = raw.firstIndex(of: 0) ?? bounded
    return Array(raw[..<end])
  }
}
