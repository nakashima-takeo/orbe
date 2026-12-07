import Darwin
import Foundation

extension HarnessFileConfinement {
  enum EntryNameLookup {
    case exact([UInt8])
    case notFound
    case fallback
  }

  private static let attrNameBufferWordCount = (12 + Int(MAXPATHLEN) + 3) / 4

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

  /// `getattrlistat(ATTR_CMN_NAME)` の O(1) 照合でオンディスク生バイト名を取得する。
  /// 非ディレクトリのハードリンク（`st_nlink > 1`）は別リンク名を返し得るため `.fallback` を返す。
  static func exactEntryNameBytes(
    dirFd: Int32, name: String, stat st: stat
  ) throws -> EntryNameLookup {
    if (st.st_mode & S_IFMT) != S_IFDIR, st.st_nlink > 1 {
      return .fallback
    }
    var attrs = makeCommonNameAttrList()
    var words = [UInt32](repeating: 0, count: attrNameBufferWordCount)
    let status = words.withUnsafeMutableBytes { raw in
      getattrlistat(
        dirFd, name, &attrs, raw.baseAddress, raw.count,
        UInt(FSOPT_NOFOLLOW | FSOPT_REPORT_FULLSIZE))
    }
    return try interpretAttrNameResult(status: status, errnoCode: errno, words: words)
  }

  static func openedEntryNameBytes(fd: Int32) throws -> EntryNameLookup {
    var attrs = makeCommonNameAttrList()
    var words = [UInt32](repeating: 0, count: attrNameBufferWordCount)
    let status = words.withUnsafeMutableBytes { raw in
      fgetattrlist(fd, &attrs, raw.baseAddress, raw.count, UInt32(FSOPT_REPORT_FULLSIZE))
    }
    return try interpretAttrNameResult(status: status, errnoCode: errno, words: words)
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
      return try scanExactDirectoryEntry(
        dirFd: dirFd, expected: expected, maxEntries: Limits.maxExactCaseScanEntries)
    }
  }

  /// symlink 解決トレース用にエントリのオンディスク実名バイト列を一意に確定する。
  static func resolveActualEntryNameBytes(
    dirFd: Int32, name: String, stat st: stat, maxEntries: Int
  ) throws -> [UInt8] {
    switch try exactEntryNameBytes(dirFd: dirFd, name: name, stat: st) {
    case .exact(let actual):
      return actual
    case .notFound:
      throw Failure.unreadable
    case .fallback:
      return try scanUniqueEntryNameBytes(
        dirFd: dirFd, expected: Array(name.utf8), targetId: FileId(st), maxEntries: maxEntries)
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

  private static func makeCommonNameAttrList() -> attrlist {
    var attrs = attrlist()
    attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    attrs.commonattr = attrgroup_t(ATTR_CMN_NAME)
    return attrs
  }

  private static func interpretAttrNameResult(
    status: Int32, errnoCode: Int32, words: [UInt32]
  ) throws -> EntryNameLookup {
    if status == 0 {
      let decoded = words.withUnsafeBytes { decodeAttrCommonName($0) }
      return decoded.map(EntryNameLookup.exact) ?? .fallback
    }
    switch errnoCode {
    case ENOENT:
      return .notFound
    case ENOTSUP, EOPNOTSUPP, EINVAL:
      return .fallback
    default:
      throw mapErrno(errnoCode, whenSymlink: false)
    }
  }

  private static func decodeAttrCommonName(_ raw: UnsafeRawBufferPointer) -> [UInt8]? {
    guard raw.count >= 12 else { return nil }
    let totalLength = Int(raw.load(fromByteOffset: 0, as: UInt32.self))
    let dataOffset = Int(raw.load(fromByteOffset: 4, as: Int32.self))
    let dataLength = Int(raw.load(fromByteOffset: 8, as: UInt32.self))
    guard totalLength >= 12, totalLength <= raw.count, dataOffset >= 8, dataLength >= 1 else {
      return nil
    }
    let start = 4 + dataOffset
    guard start <= totalLength, dataLength <= totalLength - start else { return nil }
    let end = start + dataLength
    guard raw[end - 1] == 0 else { return nil }
    let bytes = Array(raw[start..<(end - 1)])
    guard !bytes.contains(0) else { return nil }
    return bytes
  }

  private static func scanExactDirectoryEntry(
    dirFd: Int32, expected: [UInt8], maxEntries: Int
  ) throws -> Bool {
    let dir = try duplicateAndOpenDir(dirFd)
    defer { closedir(dir) }
    var count = 0
    while let bytes = try nextDirectoryEntryBytes(dir) {
      if isDotOrDotDot(bytes) { continue }
      count += 1
      guard count <= maxEntries else { throw Failure.unreadable }
      if bytes == expected { return true }
    }
    return false
  }

  private static func scanUniqueEntryNameBytes(
    dirFd: Int32, expected: [UInt8], targetId: FileId, maxEntries: Int
  ) throws -> [UInt8] {
    let dir = try duplicateAndOpenDir(dirFd)
    defer { closedir(dir) }
    var count = 0
    var matchedById: [[UInt8]] = []
    while let bytes = try nextDirectoryEntryBytes(dir) {
      if isDotOrDotDot(bytes) { continue }
      count += 1
      guard count <= maxEntries else { throw Failure.unreadable }
      if bytes == expected { return bytes }
      guard !bytes.contains(0), !bytes.contains(0x2F),
        let entryName = String(validating: bytes, as: UTF8.self)
      else { continue }
      var entryStat = stat()
      guard fstatat(dirFd, entryName, &entryStat, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
      if FileId(entryStat) == targetId {
        matchedById.append(bytes)
        if matchedById.count > 1 { throw Failure.unreadable }
      }
    }
    guard matchedById.count == 1 else { throw Failure.unreadable }
    return matchedById[0]
  }

  private static func direntNameBytes(_ entry: UnsafePointer<dirent>) -> [UInt8] {
    let length = Int(entry.pointee.d_namlen)
    guard let offset = MemoryLayout<dirent>.offset(of: \.d_name) else { return [] }
    return Array(
      UnsafeRawBufferPointer(start: UnsafeRawPointer(entry).advanced(by: offset), count: length))
  }
}
