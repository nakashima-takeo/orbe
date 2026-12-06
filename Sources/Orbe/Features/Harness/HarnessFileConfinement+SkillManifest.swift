import CryptoKit
import Darwin
import Foundation

extension HarnessFileConfinement {
  private enum SkillMarkdownTarget {
    case rootRegularFile
    case symlinkTarget(FileId)
  }

  private enum ManifestEntry {
    case file(pathBytes: [UInt8], size: Int, sha256Hex: String, executable: Bool)
    case directory(pathBytes: [UInt8])
    case symlink(pathBytes: [UInt8], targetBytes: [UInt8])

    var pathBytes: [UInt8] {
      switch self {
      case .file(let bytes, _, _, _), .directory(let bytes), .symlink(let bytes, _):
        bytes
      }
    }
  }

  /// リポジトリ層スキルディレクトリを有界走査し、`SKILL.md` 単一読込と決定論的マニフェスト SHA-256 を返す。
  static func readRepositorySkill(
    skillsDirFd: Int32, directoryName: String
  ) throws -> SkillReadResult {
    var rootLst = stat()
    guard fstatat(skillsDirFd, directoryName, &rootLst, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw mapErrno(errno, whenSymlink: false)
    }
    switch rootLst.st_mode & S_IFMT {
    case S_IFLNK: throw Failure.symlinkRejected
    case S_IFDIR: break
    default: throw Failure.unsupportedFileType
    }

    let rootFd = try openVerifiedDirectory(
      dirFd: skillsDirFd, name: directoryName, expected: rootLst)
    defer { close(rootFd) }
    var rootStat = stat()
    guard fstat(rootFd, &rootStat) == 0 else { throw Failure.unreadable }
    let rootId = FileId(rootStat)

    let target = try probeSkillMarkdownTarget(skillRootFd: rootFd)
    var walker = SkillWalker(boundaryFd: rootFd, rootId: rootId, skillMdTarget: target)
    try walker.walkRoot()
    guard let skillMdBytes = walker.skillMdBytes else { throw Failure.unreadable }
    if hasDirectoryCycle(vertices: walker.dirVertices, edges: walker.dirEdges) {
      throw Failure.symlinkLoop
    }
    let digest = computeManifestSHA256(entries: walker.entries)
    return SkillReadResult(skillMarkdownData: skillMdBytes, digestSHA256: digest)
  }

  private static func probeSkillMarkdownTarget(skillRootFd: Int32) throws -> SkillMarkdownTarget {
    let found = try hasExactDirectoryEntry(
      dirFd: skillRootFd, name: "SKILL.md", maxEntries: Limits.maxSkillEntries)
    guard found else { throw Failure.missingSkillFile }

    var st = stat()
    guard fstatat(skillRootFd, "SKILL.md", &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw mapErrno(errno, whenSymlink: false)
    }
    switch st.st_mode & S_IFMT {
    case S_IFREG:
      return .rootRegularFile
    case S_IFLNK:
      let targetBytes = try readlinkatBytes(dirFd: skillRootFd, name: "SKILL.md")
      let target = try decodeRelativeLinkTarget(targetBytes)
      let resolved = try resolveBeneath(
        boundaryFd: skillRootFd, startRelativeDir: [], target: target, initialHops: 1)
      switch resolved {
      case .regularFile(let fd, let fileId, _):
        close(fd)
        return .symlinkTarget(fileId)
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

  private struct SkillWalker {
    let boundaryFd: Int32
    let rootId: FileId
    let skillMdTarget: SkillMarkdownTarget
    var entryCount = 0
    var totalReadBytes = 0
    var skillMdBytes: Data?
    var entries: [ManifestEntry] = []
    var dirVertices: [FileId]
    var dirEdges: [FileId: [FileId]] = [:]

    init(boundaryFd: Int32, rootId: FileId, skillMdTarget: SkillMarkdownTarget) {
      self.boundaryFd = boundaryFd
      self.rootId = rootId
      self.skillMdTarget = skillMdTarget
      self.dirVertices = [rootId]
    }

    mutating func walkRoot() throws {
      let dupFd = fcntl(boundaryFd, F_DUPFD_CLOEXEC, 0)
      guard dupFd >= 0 else { throw Failure.unreadable }
      try walkOwnedDirectory(fd: dupFd, dirId: rootId, relativeDir: [], depth: 0)
    }

    private mutating func walkOwnedDirectory(
      fd: Int32, dirId: FileId, relativeDir: [String], depth: Int
    ) throws {
      guard let dir = fdopendir(fd) else {
        close(fd)
        throw Failure.unreadable
      }
      defer { closedir(dir) }
      rewinddir(dir)
      let currentFd = dirfd(dir)

      while let nameBytes = try nextDirectoryEntryBytes(dir) {
        if isDotOrDotDot(nameBytes) { continue }
        entryCount += 1
        guard entryCount <= Limits.maxSkillEntries else { throw Failure.skillTooManyEntries }
        guard !nameBytes.contains(0), !nameBytes.contains(UInt8(ascii: "/")),
          let name = String(bytes: nameBytes, encoding: .utf8)
        else { throw Failure.invalidUTF8Path }

        try visitEntry(
          name: name, currentFd: currentFd, dirId: dirId, relativeDir: relativeDir, depth: depth)
      }
    }

    private mutating func visitEntry(
      name: String, currentFd: Int32, dirId: FileId, relativeDir: [String], depth: Int
    ) throws {
      var st = stat()
      guard fstatat(currentFd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
        throw mapErrno(errno, whenSymlink: false)
      }
      let relComponents = relativeDir + [name]
      let relPath = relComponents.joined(separator: "/")
      let relPathBytes = Array(relPath.utf8)

      switch st.st_mode & S_IFMT {
      case S_IFREG:
        try recordRegularFile(
          dirFd: currentFd, name: name, relPath: relPath, relPathBytes: relPathBytes, expected: st)
      case S_IFDIR:
        let nextDepth = depth + 1
        guard nextDepth <= Limits.maxSkillDepth else { throw Failure.skillDepthExceeded }
        let subFd = try openVerifiedDirectory(dirFd: currentFd, name: name, expected: st)
        let subId = FileId(st)
        entries.append(.directory(pathBytes: relPathBytes))
        dirVertices.append(subId)
        dirEdges[dirId, default: []].append(subId)
        try walkOwnedDirectory(
          fd: subFd, dirId: subId, relativeDir: relComponents, depth: nextDepth)
      case S_IFLNK:
        let rawTargetBytes = try readlinkatBytes(dirFd: currentFd, name: name)
        let target = try decodeRelativeLinkTarget(rawTargetBytes)
        let resolved = try resolveBeneath(
          boundaryFd: boundaryFd, startRelativeDir: relativeDir, target: target, initialHops: 1)
        switch resolved {
        case .regularFile(let fd, _, _):
          close(fd)
        case .directory(let fd, let targetDirId, _):
          close(fd)
          dirEdges[dirId, default: []].append(targetDirId)
        }
        entries.append(.symlink(pathBytes: relPathBytes, targetBytes: rawTargetBytes))
      default:
        throw Failure.unsupportedFileType
      }
    }

    private mutating func recordRegularFile(
      dirFd: Int32, name: String, relPath: String, relPathBytes: [UInt8], expected: stat
    ) throws {
      let fd = try openVerifiedRegularFile(dirFd: dirFd, name: name, expected: expected)
      defer { close(fd) }
      var opened = stat()
      guard fstat(fd, &opened) == 0 else { throw Failure.unreadable }

      let shouldCapture = matchesSkillMarkdown(relPath: relPath, fileId: FileId(opened))
      var hasher = SHA256()
      var fileBytes = 0
      var captured = Data()

      try readChunks(fd: fd) { chunk, count in
        totalReadBytes += count
        guard totalReadBytes <= Limits.maxSkillTotalBytes else { throw Failure.skillTooLarge }
        fileBytes += count
        chunk.withUnsafeBytes { raw in
          hasher.update(
            bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: count))
        }
        if shouldCapture {
          guard captured.count + count <= Limits.maxMarkdownBytes else {
            throw Failure.fileTooLarge
          }
          captured.append(chunk, count: count)
        }
      }

      if shouldCapture { skillMdBytes = captured }
      entries.append(
        .file(
          pathBytes: relPathBytes,
          size: fileBytes,
          sha256Hex: sha256Hex(hasher.finalize()),
          executable: (opened.st_mode & 0o111) != 0
        ))
    }

    private func matchesSkillMarkdown(relPath: String, fileId: FileId) -> Bool {
      guard skillMdBytes == nil else { return false }
      switch skillMdTarget {
      case .rootRegularFile: return relPath == "SKILL.md"
      case .symlinkTarget(let targetId): return fileId == targetId
      }
    }
  }

  /// 全実ディレクトリの包含辺＋ディレクトリ symlink 辺に対する反復 3 色 DFS で閉路を検出する。
  static func hasDirectoryCycle(vertices: [FileId], edges: [FileId: [FileId]]) -> Bool {
    var color: [FileId: UInt8] = [:]
    color.reserveCapacity(vertices.count)
    for start in vertices where color[start] == nil {
      color[start] = 1
      var stack: [(node: FileId, nextIndex: Int)] = [(start, 0)]
      while let top = stack.last {
        let neighbors = edges[top.node] ?? []
        if top.nextIndex < neighbors.count {
          stack[stack.count - 1].nextIndex = top.nextIndex + 1
          let next = neighbors[top.nextIndex]
          switch color[next] ?? 0 {
          case 1: return true
          case 0:
            color[next] = 1
            stack.append((next, 0))
          default: break
          }
        } else {
          color[top.node] = 2
          stack.removeLast()
        }
      }
    }
    return false
  }

  private static func computeManifestSHA256(entries: [ManifestEntry]) -> String {
    let sorted = entries.sorted { $0.pathBytes.lexicographicallyPrecedes($1.pathBytes) }
    var hasher = SHA256()
    hasher.update(data: Data("orbe-harness-skill-v1\n".utf8))
    for entry in sorted {
      switch entry {
      case .file(let pathBytes, let size, let digest, let executable):
        hasher.update(data: Data("F \(pathBytes.count):".utf8))
        hasher.update(data: Data(pathBytes))
        hasher.update(data: Data(" \(size):\(digest) \(executable ? "1" : "0")\n".utf8))
      case .directory(let pathBytes):
        hasher.update(data: Data("D \(pathBytes.count):".utf8))
        hasher.update(data: Data(pathBytes))
        hasher.update(data: Data("\n".utf8))
      case .symlink(let pathBytes, let targetBytes):
        hasher.update(data: Data("L \(pathBytes.count):".utf8))
        hasher.update(data: Data(pathBytes))
        hasher.update(data: Data(" \(targetBytes.count):".utf8))
        hasher.update(data: Data(targetBytes))
        hasher.update(data: Data("\n".utf8))
      }
    }
    return sha256Hex(hasher.finalize())
  }
}
