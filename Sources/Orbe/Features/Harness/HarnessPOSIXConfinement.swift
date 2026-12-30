import Darwin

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

enum HarnessPOSIXConfinement {
  enum DirectoryListError: Error, Equatable, Sendable {
    case openFailed(errno: Int32)
    case fdOpenDirFailed(errno: Int32)
    case readFailed(errno: Int32)
    case invalidUTF8Entry

    var reason: String {
      switch self {
      case .openFailed(let code):
        "ディレクトリ記述子の複製に失敗しました（\(String(cString: strerror(code)))）"
      case .fdOpenDirFailed(let code):
        "ディレクトリの列挙開始に失敗しました（\(String(cString: strerror(code)))）"
      case .readFailed(let code):
        "ディレクトリの列挙に失敗しました（\(String(cString: strerror(code)))）"
      case .invalidUTF8Entry:
        "ディレクトリエントリ名が不正な UTF-8 です"
      }
    }
  }

  static func dupCloexec(_ fd: Int32) -> Int32 {
    fcntl(fd, F_DUPFD_CLOEXEC, 0)
  }

  static func resolvedPath(forFD fd: Int32) -> String? {
    var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
    let rc = buffer.withUnsafeMutableBytes { raw -> Int32 in
      guard let base = raw.baseAddress else { return -1 }
      return fcntl(fd, F_GETPATH, base)
    }
    guard rc == 0, let nulIndex = buffer.firstIndex(of: 0), nulIndex > 0 else { return nil }
    return String(validating: buffer[..<nulIndex], as: UTF8.self)
  }

  static func cloneDirectoryFD(_ dirFD: Int32) -> Int32 {
    openat(dirFD, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
  }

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

  static func nextDirectoryEntryBytes(_ dir: UnsafeMutablePointer<DIR>) throws -> [UInt8]? {
    errno = 0
    guard let entry = readdir(dir) else {
      if errno != 0 { throw DirectoryListError.readFailed(errno: errno) }
      return nil
    }
    return DirectoryEntry.nameBytes(entry)
  }

  static func isDotOrDotDot(_ bytes: [UInt8]) -> Bool {
    (bytes.count == 1 && bytes[0] == 0x2E)
      || (bytes.count == 2 && bytes[0] == 0x2E && bytes[1] == 0x2E)
  }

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
