import CryptoKit
import Darwin
import Foundation

extension HarnessFileConfinement {
  static func openRepositoryRoot(path: String) -> DirectoryOpenOutcome {
    guard !path.isEmpty, !path.utf8.contains(0) else { return .failed(.unreadable) }
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else {
      return errno == ENOENT ? .absent : .failed(mapErrno(errno, whenSymlink: false))
    }
    return .opened(fd)
  }

  static func openRepositorySubdirectory(parentFd: Int32, name: String) -> DirectoryOpenOutcome {
    guard !name.isEmpty, !name.utf8.contains(0) else { return .failed(.unreadable) }
    var lst = stat()
    guard fstatat(parentFd, name, &lst, AT_SYMLINK_NOFOLLOW) == 0 else {
      return errno == ENOENT ? .absent : .failed(mapErrno(errno, whenSymlink: false))
    }
    guard let exactOutcome = checkExactEntryOutcome(dirFd: parentFd, name: name, stat: lst) else {
      let mode = lst.st_mode & S_IFMT
      guard mode == S_IFDIR else {
        return .failed(mode == S_IFLNK ? .symlinkRejected : .notADirectory)
      }
      let fd = openat(parentFd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else {
        if errno == ENOENT { return .absent }
        return .failed(errno == ELOOP ? .symlinkRejected : mapErrno(errno, whenSymlink: false))
      }
      var openedStat = stat()
      guard fstat(fd, &openedStat) == 0,
        (openedStat.st_mode & S_IFMT) == S_IFDIR,
        FileId(openedStat) == FileId(lst)
      else {
        close(fd)
        return .failed(.unreadable)
      }
      return finalizeOpenedRepositoryDirectory(fd: fd, expectedName: name)
    }
    return exactOutcome
  }

  private static func checkExactEntryOutcome(
    dirFd: Int32, name: String, stat st: stat
  ) -> DirectoryOpenOutcome? {
    do {
      return try hasExactDirectoryEntry(dirFd: dirFd, name: name, stat: st) ? nil : .absent
    } catch let failure as Failure {
      return .failed(failure)
    } catch {
      return .failed(.unreadable)
    }
  }

  static func openUserDirectory(path: String) -> DirectoryOpenOutcome {
    guard !path.isEmpty, !path.utf8.contains(0) else { return .failed(.unreadable) }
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
    guard !name.isEmpty, !name.utf8.contains(0) else { return .failed(.unreadable) }
    var lst = stat()
    guard fstatat(parentFd, name, &lst, AT_SYMLINK_NOFOLLOW) == 0 else {
      return errno == ENOENT ? .absent : .failed(mapErrno(errno, whenSymlink: false))
    }
    do {
      guard try hasExactDirectoryEntry(dirFd: parentFd, name: name, stat: lst) else {
        return .absent
      }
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
    guard !boundaryPath.isEmpty, !boundaryPath.utf8.contains(0) else { throw Failure.unreadable }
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
      var budget = maxBytes
      return try streamReadAndHash(fd: fd, maxBytes: maxBytes, remainingBudget: &budget)
    case .directory(let fd, _, _):
      close(fd)
      throw Failure.notARegularFile
    }
  }

  static func readRepositoryRole(
    rolesDirFd: Int32, fileName: String
  ) throws -> ConfinedFileResult {
    var budget = Limits.maxRoleLayerTotalBytes
    return try readRepositoryRole(
      rolesDirFd: rolesDirFd, fileName: fileName, remainingBudget: &budget)
  }

  static func readRepositoryRole(
    rolesDirFd: Int32, fileName: String, remainingBudget: inout Int
  ) throws -> ConfinedFileResult {
    var st = stat()
    guard fstatat(rolesDirFd, fileName, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw mapErrno(errno, whenSymlink: false)
    }
    switch st.st_mode & S_IFMT {
    case S_IFREG:
      let fd = try openVerifiedRegularFile(dirFd: rolesDirFd, name: fileName, expected: st)
      defer { close(fd) }
      return try streamReadAndHash(
        fd: fd, maxBytes: Limits.maxMarkdownBytes, remainingBudget: &remainingBudget)
    case S_IFLNK:
      let targetBytes = try readlinkatBytes(dirFd: rolesDirFd, name: fileName)
      let target = try decodeRelativeLinkTarget(targetBytes)
      let resolved = try resolveBeneath(
        boundaryFd: rolesDirFd, startRelativeDir: [], target: target, initialHops: 1)
      switch resolved {
      case .regularFile(let fd, _, _):
        defer { close(fd) }
        return try streamReadAndHash(
          fd: fd, maxBytes: Limits.maxMarkdownBytes, remainingBudget: &remainingBudget)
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
    var budget = Limits.maxSkillLayerTotalBytes
    return try readUserSkillMarkdown(
      skillsDirFd: skillsDirFd, directoryName: directoryName, remainingBudget: &budget)
  }

  static func readUserSkillMarkdown(
    skillsDirFd: Int32, directoryName: String, remainingBudget: inout Int
  ) throws -> Data {
    var entryStat = stat()
    guard fstatat(skillsDirFd, directoryName, &entryStat, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw mapErrno(errno, whenSymlink: false)
    }
    let wasSymlink = (entryStat.st_mode & S_IFMT) == S_IFLNK
    let skillDirFd = openat(skillsDirFd, directoryName, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard skillDirFd >= 0 else { throw mapErrno(errno, whenSymlink: wasSymlink) }
    defer { close(skillDirFd) }
    var mdStat = stat()
    guard fstatat(skillDirFd, "SKILL.md", &mdStat, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw errno == ENOENT ? Failure.missingSkillFile : mapErrno(errno, whenSymlink: false)
    }
    guard try hasExactDirectoryEntry(dirFd: skillDirFd, name: "SKILL.md", stat: mdStat) else {
      throw Failure.missingSkillFile
    }
    return try readUserMarkdownFile(
      dirFd: skillDirFd, name: "SKILL.md", remainingBudget: &remainingBudget)
  }

  static func readUserRoleMarkdown(rolesDirFd: Int32, fileName: String) throws -> Data {
    var budget = Limits.maxRoleLayerTotalBytes
    return try readUserRoleMarkdown(
      rolesDirFd: rolesDirFd, fileName: fileName, remainingBudget: &budget)
  }

  static func readUserRoleMarkdown(
    rolesDirFd: Int32, fileName: String, remainingBudget: inout Int
  ) throws -> Data {
    try readUserMarkdownFile(dirFd: rolesDirFd, name: fileName, remainingBudget: &remainingBudget)
  }

  private static func readUserMarkdownFile(
    dirFd: Int32, name: String, remainingBudget: inout Int
  ) throws -> Data {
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
      return try streamRead(
        fd: fd, maxBytes: Limits.maxMarkdownBytes, remainingBudget: &remainingBudget)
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
    if bytes.first == 0x2F { throw Failure.symlinkEscape }
    guard let target = String(validating: bytes, as: UTF8.self) else {
      throw Failure.invalidUTF8Path
    }
    return target
  }

  private static func streamReadAndHash(
    fd: Int32, maxBytes: Int, remainingBudget: inout Int
  ) throws -> ConfinedFileResult {
    var hasher = SHA256()
    var data = Data()
    try readChunks(fd: fd) { buffer, count in
      remainingBudget -= count
      guard data.count + count <= maxBytes else { throw Failure.fileTooLarge }
      guard remainingBudget >= 0 else { throw LayerBudgetExceeded() }
      buffer.withUnsafeBytes { raw in
        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: count))
      }
      data.append(buffer, count: count)
    }
    return ConfinedFileResult(data: data, digestSHA256: sha256Hex(hasher.finalize()))
  }

  private static func streamRead(
    fd: Int32, maxBytes: Int, remainingBudget: inout Int
  ) throws -> Data {
    var data = Data()
    try readChunks(fd: fd) { buffer, count in
      remainingBudget -= count
      guard data.count + count <= maxBytes else { throw Failure.fileTooLarge }
      guard remainingBudget >= 0 else { throw LayerBudgetExceeded() }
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
