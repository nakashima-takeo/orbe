import Darwin
import Foundation

/// `(st_dev, st_ino)` による POSIX カーネル同一性キー（case-insensitive APFS の表記差を吸収する）。
struct HarnessPOSIXFileID: Equatable, Hashable, Comparable, Sendable {
  let dev: dev_t
  let ino: ino_t

  init(_ st: stat) {
    self.dev = st.st_dev
    self.ino = st.st_ino
  }

  static func < (lhs: HarnessPOSIXFileID, rhs: HarnessPOSIXFileID) -> Bool {
    if lhs.dev != rhs.dev { return lhs.dev < rhs.dev }
    return lhs.ino < rhs.ino
  }
}

/// ハーネス層全体で共用する下位の純 POSIX 閉じ込めプリミティブ。
enum HarnessPOSIXConfinement {
  enum DirectoryListError: Error, Equatable, Sendable {
    case openFailed(errno: Int32)
    case fdOpenDirFailed(errno: Int32)
    case readFailed(errno: Int32)
    case invalidLayout
    case invalidUTF8Entry
  }

  /// `FD_CLOEXEC` 付きで FD を複製する（子プロセスへの FD 継承を防ぐ）。
  static func dupCloexec(_ fd: Int32) -> Int32 {
    fcntl(fd, F_DUPFD_CLOEXEC, 0)
  }

  /// `F_GETPATH` で FD の実体パスを取得し、厳格 UTF-8 検証を通して返す。
  static func resolvedPath(forFD fd: Int32) -> String? {
    var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
    let rc = buffer.withUnsafeMutableBytes { raw -> Int32 in
      guard let base = raw.baseAddress else { return -1 }
      return fcntl(fd, F_GETPATH, base)
    }
    guard rc == 0, let nulIndex = buffer.firstIndex(of: 0), nulIndex > 0 else { return nil }
    return String(validating: buffer[..<nulIndex], as: UTF8.self)
  }

  /// `f_offset` を共有しない独立 open file description としてディレクトリ FD を複製する。
  static func cloneDirectoryFD(_ dirFD: Int32) -> Int32 {
    openat(dirFD, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
  }

  /// `dirFD` から独立 open file description の `DIR*` を開く（呼出元が `closedir` 責務を持つ）。
  static func openDirectoryStream(forFD dirFD: Int32) throws -> UnsafeMutablePointer<DIR> {
    let clonedFD = cloneDirectoryFD(dirFD)
    guard clonedFD >= 0 else { throw DirectoryListError.openFailed(errno: errno) }
    guard let dir = fdopendir(clonedFD) else {
      let code = errno
      Darwin.close(clonedFD)
      throw DirectoryListError.fdOpenDirFailed(errno: code)
    }
    return dir
  }

  /// 開かれた `DIR*` から次のエントリの生バイト名を読む。終端は `nil`、エラー時は `DirectoryListError` を投げる。
  static func nextDirectoryEntryBytes(_ dir: UnsafeMutablePointer<DIR>) throws -> [UInt8]? {
    guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name) else {
      throw DirectoryListError.invalidLayout
    }
    errno = 0
    guard let entry = readdir(dir) else {
      if errno != 0 { throw DirectoryListError.readFailed(errno: errno) }
      return nil
    }
    let bounded = max(
      0, min(Int(entry.pointee.d_namlen), Int(entry.pointee.d_reclen) - nameOffset))
    let raw = UnsafeRawBufferPointer(
      start: UnsafeRawPointer(entry).advanced(by: nameOffset), count: bounded)
    let end = raw.firstIndex(of: 0) ?? bounded
    return Array(raw[..<end])
  }

  static func isDotOrDotDot(_ bytes: [UInt8]) -> Bool {
    (bytes.count == 1 && bytes[0] == 0x2E)
      || (bytes.count == 2 && bytes[0] == 0x2E && bytes[1] == 0x2E)
  }

  /// 独立 open file description（`openat(".", O_CLOEXEC)`）で元 FD の `f_offset` を共有せず列挙し、
  /// `.`・`..` を除外した厳格 UTF-8 検証済みエントリ名一覧を返す。
  static func listDirectoryNames(dirFD: Int32) throws -> [String] {
    let dir = try openDirectoryStream(forFD: dirFD)
    defer { closedir(dir) }
    var names: [String] = []
    while let bytes = try nextDirectoryEntryBytes(dir) {
      if isDotOrDotDot(bytes) { continue }
      guard !bytes.contains(0), !bytes.contains(0x2F),
        let name = String(validating: bytes, as: UTF8.self)
      else {
        throw DirectoryListError.invalidUTF8Entry
      }
      names.append(name)
    }
    return names
  }
}
