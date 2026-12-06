import CryptoKit
import Darwin
import Foundation

extension HarnessFileConfinement {
  static func openRepositoryRoot(path: String) -> DirectoryOpenOutcome {
    guard !path.isEmpty, !path.contains("\0") else { return .failed(.unreadable) }
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else {
      return errno == ENOENT ? .absent : .failed(mapErrno(errno, whenSymlink: false))
    }
    return .opened(fd)
  }

  static func openRepositorySubdirectory(parentFd: Int32, name: String) -> DirectoryOpenOutcome {
    guard !name.isEmpty, !name.contains("\0") else { return .failed(.unreadable) }
    var lst = stat()
    guard fstatat(parentFd, name, &lst, AT_SYMLINK_NOFOLLOW) == 0 else {
      return errno == ENOENT ? .absent : .failed(mapErrno(errno, whenSymlink: false))
    }
    let mode = lst.st_mode & S_IFMT
    if mode != S_IFDIR {
      // 大文字小文字非区別 APFS で別表記のエントリを誤認しないよう生バイト名で照合する。
      let matchesCase = (try? hasExactDirectoryEntry(dirFd: parentFd, name: name)) ?? true
      guard matchesCase else { return .absent }
      return .failed(mode == S_IFLNK ? .symlinkRejected : .notADirectory)
    }
    let fd = openat(parentFd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else {
      if errno == ENOENT { return .absent }
      if errno == ELOOP { return .failed(.symlinkRejected) }
      return .failed(mapErrno(errno, whenSymlink: false))
    }
    var openedStat = stat()
    guard fstat(fd, &openedStat) == 0,
      (openedStat.st_mode & S_IFMT) == S_IFDIR,
      FileId(openedStat) == FileId(lst)
    else {
      close(fd)
      return .failed(.unreadable)
    }
    if let actualName = lastPathComponent(ofFd: fd), actualName != name {
      close(fd)
      return .absent
    }
    return .opened(fd)
  }

  static func openUserDirectory(path: String) -> DirectoryOpenOutcome {
    guard !path.isEmpty, !path.contains("\0") else { return .failed(.unreadable) }
    var lst = stat()
    guard lstat(path, &lst) == 0 else {
      return errno == ENOENT ? .absent : .failed(mapErrno(errno, whenSymlink: false))
    }
    let wasSymlink = (lst.st_mode & S_IFMT) == S_IFLNK
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else {
      if errno == ENOENT, !wasSymlink { return .absent }
      return .failed(mapErrno(errno, whenSymlink: wasSymlink))
    }
    return .opened(fd)
  }

  static func openUserSubdirectory(parentFd: Int32, name: String) -> DirectoryOpenOutcome {
    guard !name.isEmpty, !name.contains("\0") else { return .failed(.unreadable) }
    var lst = stat()
    guard fstatat(parentFd, name, &lst, AT_SYMLINK_NOFOLLOW) == 0 else {
      return errno == ENOENT ? .absent : .failed(mapErrno(errno, whenSymlink: false))
    }
    do {
      guard try hasExactDirectoryEntry(dirFd: parentFd, name: name) else { return .absent }
    } catch let failure as Failure {
      return .failed(failure)
    } catch {
      return .failed(.unreadable)
    }
    let wasSymlink = (lst.st_mode & S_IFMT) == S_IFLNK
    let fd = openat(parentFd, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else {
      if errno == ENOENT, !wasSymlink { return .absent }
      return .failed(mapErrno(errno, whenSymlink: wasSymlink))
    }
    return .opened(fd)
  }

  /// 境界ディレクトリ配下の単一通常ファイルを `RESOLVE_BENEATH` 相当の逐次検証で 1 回読みし、生バイト SHA-256 を返す。
  static func readConfinedFile(
    boundaryPath: String,
    relativePath: String,
    maxBytes: Int = Limits.maxMarkdownBytes,
    exactCase: Bool = true
  ) throws -> ConfinedFileResult {
    guard !boundaryPath.isEmpty, !boundaryPath.contains("\0") else { throw Failure.unreadable }
    let boundaryFd = open(boundaryPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard boundaryFd >= 0 else { throw mapErrno(errno, whenSymlink: false) }
    defer { close(boundaryFd) }
    let resolved = try resolveBeneath(
      boundaryFd: boundaryFd,
      startRelativeDir: [],
      target: relativePath,
      exactCase: exactCase
    )
    switch resolved {
    case .regularFile(let fd, _, _):
      defer { close(fd) }
      return try streamReadAndHash(fd: fd, maxBytes: maxBytes)
    case .directory(let fd, _, _):
      close(fd)
      throw Failure.notARegularFile
    }
  }

  static func readRepositoryRole(
    rolesDirFd: Int32, fileName: String
  ) throws -> ConfinedFileResult {
    var st = stat()
    guard fstatat(rolesDirFd, fileName, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw mapErrno(errno, whenSymlink: false)
    }
    switch st.st_mode & S_IFMT {
    case S_IFREG:
      let fd = try openVerifiedRegularFile(dirFd: rolesDirFd, name: fileName, expected: st)
      defer { close(fd) }
      return try streamReadAndHash(fd: fd, maxBytes: Limits.maxMarkdownBytes)
    case S_IFLNK:
      let targetBytes = try readlinkatBytes(dirFd: rolesDirFd, name: fileName)
      let target = try decodeRelativeLinkTarget(targetBytes)
      let resolved = try resolveBeneath(
        boundaryFd: rolesDirFd, startRelativeDir: [], target: target, initialHops: 1)
      switch resolved {
      case .regularFile(let fd, _, _):
        defer { close(fd) }
        return try streamReadAndHash(fd: fd, maxBytes: Limits.maxMarkdownBytes)
      case .directory(let fd, _, _):
        close(fd)
        throw Failure.notARegularFile
      }
    case S_IFDIR:
      throw Failure.notARegularFile
    default:
      throw Failure.unsupportedFileType
    }
  }

  static func readUserSkillMarkdown(skillsDirFd: Int32, directoryName: String) throws -> Data {
    var entryStat = stat()
    guard fstatat(skillsDirFd, directoryName, &entryStat, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw mapErrno(errno, whenSymlink: false)
    }
    let wasSymlink = (entryStat.st_mode & S_IFMT) == S_IFLNK
    let skillDirFd = openat(skillsDirFd, directoryName, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard skillDirFd >= 0 else { throw mapErrno(errno, whenSymlink: wasSymlink) }
    defer { close(skillDirFd) }
    guard try hasExactDirectoryEntry(dirFd: skillDirFd, name: "SKILL.md") else {
      throw Failure.missingSkillFile
    }
    return try readUserMarkdownFile(dirFd: skillDirFd, name: "SKILL.md")
  }

  static func readUserRoleMarkdown(rolesDirFd: Int32, fileName: String) throws -> Data {
    try readUserMarkdownFile(dirFd: rolesDirFd, name: fileName)
  }

  private static func readUserMarkdownFile(dirFd: Int32, name: String) throws -> Data {
    var lst = stat()
    guard fstatat(dirFd, name, &lst, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw mapErrno(errno, whenSymlink: false)
    }
    let wasSymlink = (lst.st_mode & S_IFMT) == S_IFLNK
    let fd = openat(dirFd, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw mapErrno(errno, whenSymlink: wasSymlink) }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0 else { throw Failure.unreadable }
    switch st.st_mode & S_IFMT {
    case S_IFREG:
      return try streamRead(fd: fd, maxBytes: Limits.maxMarkdownBytes)
    case S_IFDIR:
      throw Failure.notARegularFile
    default:
      throw Failure.unsupportedFileType
    }
  }

  static func openVerifiedRegularFile(
    dirFd: Int32, name: String, expected: stat
  ) throws -> Int32 {
    let fd = openat(dirFd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw mapErrno(errno, whenSymlink: false) }
    var opened = stat()
    guard fstat(fd, &opened) == 0,
      (opened.st_mode & S_IFMT) == S_IFREG,
      FileId(opened) == FileId(expected)
    else {
      close(fd)
      throw Failure.unreadable
    }
    return fd
  }

  static func openVerifiedDirectory(
    dirFd: Int32, name: String, expected: stat
  ) throws -> Int32 {
    let fd = openat(dirFd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw mapErrno(errno, whenSymlink: false) }
    var opened = stat()
    guard fstat(fd, &opened) == 0,
      (opened.st_mode & S_IFMT) == S_IFDIR,
      FileId(opened) == FileId(expected)
    else {
      close(fd)
      throw Failure.unreadable
    }
    return fd
  }

  static func readlinkatBytes(dirFd: Int32, name: String) throws -> [UInt8] {
    var buffer = [UInt8](repeating: 0, count: Limits.maxSymlinkTargetBytes)
    let length = buffer.withUnsafeMutableBufferPointer { ptr -> Int in
      guard let base = ptr.baseAddress else { return -1 }
      return base.withMemoryRebound(to: CChar.self, capacity: ptr.count) { cPtr in
        readlinkat(dirFd, name, cPtr, ptr.count)
      }
    }
    guard length > 0 else {
      if length == 0 { throw Failure.symlinkTargetInvalid }
      throw mapErrno(errno, whenSymlink: true)
    }
    guard length < Limits.maxSymlinkTargetBytes else { throw Failure.symlinkTargetInvalid }
    let bytes = Array(buffer.prefix(length))
    guard !bytes.contains(0) else { throw Failure.symlinkTargetInvalid }
    return bytes
  }

  static func decodeRelativeLinkTarget(_ bytes: [UInt8]) throws -> String {
    guard !bytes.isEmpty, bytes.count < Limits.maxSymlinkTargetBytes, !bytes.contains(0) else {
      throw Failure.symlinkTargetInvalid
    }
    if bytes.first == UInt8(ascii: "/") { throw Failure.symlinkEscape }
    guard let target = String(bytes: bytes, encoding: .utf8) else {
      throw Failure.invalidUTF8Path
    }
    return target
  }

  static func streamReadAndHash(fd: Int32, maxBytes: Int) throws -> ConfinedFileResult {
    var hasher = SHA256()
    var data = Data()
    try readChunks(fd: fd) { buffer, count in
      guard data.count + count <= maxBytes else { throw Failure.fileTooLarge }
      buffer.withUnsafeBytes { raw in
        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: count))
      }
      data.append(buffer, count: count)
    }
    return ConfinedFileResult(data: data, digestSHA256: sha256Hex(hasher.finalize()))
  }

  static func streamRead(fd: Int32, maxBytes: Int) throws -> Data {
    var data = Data()
    try readChunks(fd: fd) { buffer, count in
      guard data.count + count <= maxBytes else { throw Failure.fileTooLarge }
      data.append(buffer, count: count)
    }
    return data
  }

  static func readChunks(fd: Int32, onChunk: ([UInt8], Int) throws -> Void) throws {
    var buffer = [UInt8](repeating: 0, count: Limits.streamBufferSize)
    while true {
      let count = buffer.withUnsafeMutableBytes { raw in read(fd, raw.baseAddress, raw.count) }
      if count > 0 {
        try onChunk(buffer, count)
      } else if count == 0 {
        return
      } else if errno != EINTR {
        throw Failure.unreadable
      }
    }
  }

  /// `readdir` の生 `d_name` バイト一致でエントリ存在を確認する（大文字小文字非区別 APFS 対策）。
  static func hasExactDirectoryEntry(
    dirFd: Int32, name: String, maxEntries: Int? = nil
  ) throws -> Bool {
    if maxEntries == nil, try !entryExistsCaseInsensitive(dirFd: dirFd, name: name) {
      return false
    }
    let dir = try duplicateAndOpenDir(dirFd)
    defer { closedir(dir) }
    let expected = Array(name.utf8)
    var count = 0
    while let bytes = try nextDirectoryEntryBytes(dir) {
      if isDotOrDotDot(bytes) { continue }
      if let maxEntries {
        count += 1
        guard count <= maxEntries else { throw Failure.skillTooManyEntries }
      }
      if bytes == expected { return true }
    }
    return false
  }

  private static func entryExistsCaseInsensitive(dirFd: Int32, name: String) throws -> Bool {
    var st = stat()
    if fstatat(dirFd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 { return true }
    if errno == ENOENT { return false }
    throw mapErrno(errno, whenSymlink: false)
  }

  static func duplicateAndOpenDir(_ dirFd: Int32) throws -> UnsafeMutablePointer<DIR> {
    let dupFd = fcntl(dirFd, F_DUPFD_CLOEXEC, 0)
    guard dupFd >= 0 else { throw Failure.unreadable }
    guard let dir = fdopendir(dupFd) else {
      close(dupFd)
      throw Failure.unreadable
    }
    rewinddir(dir)
    return dir
  }

  static func nextDirectoryEntryBytes(_ dir: UnsafeMutablePointer<DIR>) throws -> [UInt8]? {
    errno = 0
    guard let entry = readdir(dir) else {
      if errno != 0 { throw Failure.unreadable }
      return nil
    }
    return direntNameBytes(entry)
  }

  static func direntNameBytes(_ entry: UnsafePointer<dirent>) -> [UInt8] {
    let length = Int(entry.pointee.d_namlen)
    guard let offset = MemoryLayout<dirent>.offset(of: \.d_name) else { return [] }
    let base = UnsafeRawPointer(entry).advanced(by: offset).assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: base, count: length))
  }

  static func isDotOrDotDot(_ bytes: [UInt8]) -> Bool {
    (bytes.count == 1 && bytes[0] == UInt8(ascii: "."))
      || (bytes.count == 2 && bytes[0] == UInt8(ascii: ".") && bytes[1] == UInt8(ascii: "."))
  }

  static func lastPathComponent(ofFd fd: Int32) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
    return (String(cString: buffer) as NSString).lastPathComponent
  }

  static func sha256Hex(_ digest: SHA256.Digest) -> String {
    digest.map { byte in
      let hi = String(byte >> 4, radix: 16, uppercase: false)
      let lo = String(byte & 0x0F, radix: 16, uppercase: false)
      return hi + lo
    }.joined()
  }

  static func mapErrno(_ code: Int32, whenSymlink: Bool) -> Failure {
    switch code {
    case ENOENT: whenSymlink ? .brokenSymlink : .notFound
    case ENOTDIR: .notADirectory
    case ELOOP: .symlinkLoop
    case EACCES, EPERM: .permissionDenied
    case ENAMETOOLONG: .symlinkTargetInvalid
    default: .unreadable
    }
  }
}
