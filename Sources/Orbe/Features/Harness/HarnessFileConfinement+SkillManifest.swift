import CryptoKit
import Darwin
import Foundation

extension HarnessFileConfinement {
  private static let skillMarkdownNameBytes = Array("SKILL.md".utf8)

  private struct ExpectedSkillSymlink {
    let fileId: HarnessPOSIXFileID
    let trace: SymlinkResolutionTrace
  }

  private struct DirectoryContext {
    let fd: Int32
    let id: HarnessPOSIXFileID
    let relativeDir: [String]
    let depth: Int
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

  static func readRepositorySkill(
    skillsDirFd: Int32, directoryName: String
  ) throws -> SkillReadResult {
    var budget = Limits.maxSkillLayerTotalBytes
    return try readRepositorySkill(
      skillsDirFd: skillsDirFd, directoryName: directoryName, remainingBudget: &budget)
  }

  /// リポジトリ層スキルディレクトリを単一パスで有界走査し、`SKILL.md` 単一ストリーム読込と
  /// 決定論的マニフェスト SHA-256 を返す。
  static func readRepositorySkill(
    skillsDirFd: Int32, directoryName: String, remainingBudget: inout Int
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
    let rootId = HarnessPOSIXFileID(rootStat)

    var walker = SkillWalker(
      boundaryFd: rootFd, rootId: rootId, remainingBudget: remainingBudget)
    defer { remainingBudget = walker.remainingBudget }
    try walker.walkRoot()
    guard let skillMdBytes = walker.skillMdBytes else { throw Failure.unreadable }
    try walker.verifySkillSymlinkIfNeeded()
    if hasDirectoryCycle(vertices: walker.dirVertices, edges: walker.dirEdges) {
      throw Failure.symlinkLoop
    }
    let digest = computeManifestSHA256(entries: walker.entries)
    return SkillReadResult(skillMarkdownData: skillMdBytes, digestSHA256: digest)
  }

  private struct SkillWalker {
    let boundaryFd: Int32
    let rootId: HarnessPOSIXFileID
    var remainingBudget: Int
    var entryCount = 0
    var totalReadBytes = 0
    var skillMdBytes: Data?
    var expectedSkillSymlink: ExpectedSkillSymlink?
    var capturedSkillFileId: HarnessPOSIXFileID?
    var recordedDirectories: Set<[UInt8]> = []
    var recordedSymlinks: [[UInt8]: [UInt8]] = [:]
    var entries: [ManifestEntry] = []
    var dirVertices: [HarnessPOSIXFileID]
    var dirEdges: [HarnessPOSIXFileID: [HarnessPOSIXFileID]] = [:]

    init(boundaryFd: Int32, rootId: HarnessPOSIXFileID, remainingBudget: Int) {
      self.boundaryFd = boundaryFd
      self.rootId = rootId
      self.remainingBudget = remainingBudget
      self.dirVertices = [rootId]
    }

    mutating func walkRoot() throws {
      var rootEntries = try collectRootEntries()
      guard
        let skillIndex = rootEntries.firstIndex(where: {
          $0.nameBytes == skillMarkdownNameBytes
        })
      else {
        throw Failure.missingSkillFile
      }
      if skillIndex != 0 {
        let skillEntry = rootEntries.remove(at: skillIndex)
        rootEntries.insert(skillEntry, at: 0)
      }
      let rootContext = DirectoryContext(fd: boundaryFd, id: rootId, relativeDir: [], depth: 0)
      for item in rootEntries {
        try visitEntry(name: item.name, nameBytes: item.nameBytes, context: rootContext)
      }
    }

    func verifySkillSymlinkIfNeeded() throws {
      guard let expected = expectedSkillSymlink else { return }
      guard capturedSkillFileId == expected.fileId else { throw Failure.unreadable }
      guard expected.trace.traversedDirectories.isSubset(of: recordedDirectories) else {
        throw Failure.unreadable
      }
      for hop in expected.trace.traversedSymlinks {
        guard recordedSymlinks[hop.pathBytes] == hop.targetBytes else {
          throw Failure.unreadable
        }
      }
    }

    private mutating func collectRootEntries() throws -> [(name: String, nameBytes: [UInt8])] {
      let dir = try duplicateAndOpenDir(boundaryFd)
      defer { closedir(dir) }
      var items: [(name: String, nameBytes: [UInt8])] = []
      while let nameBytes = try nextDirectoryEntryBytes(dir) {
        if HarnessPOSIXConfinement.isDotOrDotDot(nameBytes) { continue }
        entryCount += 1
        guard entryCount <= Limits.maxSkillEntries else { throw Failure.skillTooManyEntries }
        let name = try decodeEntryName(nameBytes)
        items.append((name: name, nameBytes: nameBytes))
      }
      return items
    }

    private mutating func walkOwnedDirectory(
      fd: Int32, dirId: HarnessPOSIXFileID, relativeDir: [String], depth: Int
    ) throws {
      guard let dir = fdopendir(fd) else {
        let code = errno
        close(fd)
        throw mapErrno(code, whenSymlink: false)
      }
      defer { closedir(dir) }
      let context = DirectoryContext(
        fd: dirfd(dir), id: dirId, relativeDir: relativeDir, depth: depth)

      while let nameBytes = try nextDirectoryEntryBytes(dir) {
        if HarnessPOSIXConfinement.isDotOrDotDot(nameBytes) { continue }
        entryCount += 1
        guard entryCount <= Limits.maxSkillEntries else { throw Failure.skillTooManyEntries }
        let name = try decodeEntryName(nameBytes)
        try visitEntry(name: name, nameBytes: nameBytes, context: context)
      }
    }

    private func decodeEntryName(_ nameBytes: [UInt8]) throws -> String {
      guard !nameBytes.contains(0), !nameBytes.contains(0x2F),
        let name = String(validating: nameBytes, as: UTF8.self)
      else { throw Failure.invalidUTF8Path }
      return name
    }

    private mutating func visitEntry(
      name: String, nameBytes: [UInt8], context: DirectoryContext
    ) throws {
      var st = stat()
      guard fstatat(context.fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
        throw mapErrno(errno, whenSymlink: false)
      }
      let relComponents = context.relativeDir + [name]
      let relPathBytes = Array(relComponents.joined(separator: "/").utf8)

      if context.depth == 0, nameBytes == skillMarkdownNameBytes {
        try visitRootSkillMarkdown(
          name: name, relPathBytes: relPathBytes, stat: st, context: context)
        return
      }

      switch st.st_mode & S_IFMT {
      case S_IFREG:
        try recordRegularFile(
          dirFd: context.fd, name: name, relPathBytes: relPathBytes, expected: st)
      case S_IFDIR:
        try visitSubdirectory(
          name: name, relComponents: relComponents, relPathBytes: relPathBytes,
          stat: st, context: context)
      case S_IFLNK:
        try visitSymlink(name: name, relPathBytes: relPathBytes, context: context)
      default:
        throw Failure.unsupportedFileType
      }
    }

    private mutating func visitRootSkillMarkdown(
      name: String, relPathBytes: [UInt8], stat st: stat, context: DirectoryContext
    ) throws {
      switch st.st_mode & S_IFMT {
      case S_IFREG:
        try recordRegularFile(
          dirFd: context.fd, name: name, relPathBytes: relPathBytes, expected: st)
      case S_IFDIR:
        throw Failure.notARegularFile
      case S_IFLNK:
        let rawTargetBytes = try readlinkatBytes(dirFd: context.fd, name: name)
        let target = try decodeRelativeLinkTarget(rawTargetBytes)
        let (resolved, trace) = try resolveTracedBeneath(
          boundaryFd: boundaryFd, target: target, initialHops: 1)
        switch resolved {
        case .regularFile(let fd, let fileId, _):
          close(fd)
          expectedSkillSymlink = ExpectedSkillSymlink(fileId: fileId, trace: trace)
          entries.append(.symlink(pathBytes: relPathBytes, targetBytes: rawTargetBytes))
        case .directory(let fd, _, _):
          close(fd)
          throw Failure.notARegularFile
        }
      default:
        throw Failure.unsupportedFileType
      }
    }

    private mutating func visitSubdirectory(
      name: String, relComponents: [String], relPathBytes: [UInt8],
      stat st: stat, context: DirectoryContext
    ) throws {
      let nextDepth = context.depth + 1
      guard nextDepth <= Limits.maxSkillDepth else { throw Failure.skillDepthExceeded }
      let subFd = try openVerifiedDirectory(dirFd: context.fd, name: name, expected: st)
      let subId = HarnessPOSIXFileID(st)
      entries.append(.directory(pathBytes: relPathBytes))
      if expectedSkillSymlink != nil {
        recordedDirectories.insert(relPathBytes)
      }
      dirVertices.append(subId)
      dirEdges[context.id, default: []].append(subId)
      try walkOwnedDirectory(fd: subFd, dirId: subId, relativeDir: relComponents, depth: nextDepth)
    }

    private mutating func visitSymlink(
      name: String, relPathBytes: [UInt8], context: DirectoryContext
    ) throws {
      let rawTargetBytes = try readlinkatBytes(dirFd: context.fd, name: name)
      let target = try decodeRelativeLinkTarget(rawTargetBytes)
      let resolved = try resolveBeneath(
        boundaryFd: boundaryFd, startRelativeDir: context.relativeDir,
        target: target, initialHops: 1)
      switch resolved {
      case .regularFile(let fd, _, _):
        close(fd)
      case .directory(let fd, let targetDirId, _):
        close(fd)
        dirEdges[context.id, default: []].append(targetDirId)
      }
      if expectedSkillSymlink != nil {
        recordedSymlinks[relPathBytes] = rawTargetBytes
      }
      entries.append(.symlink(pathBytes: relPathBytes, targetBytes: rawTargetBytes))
    }

    private mutating func recordRegularFile(
      dirFd: Int32, name: String, relPathBytes: [UInt8], expected: stat
    ) throws {
      let fd = try openVerifiedRegularFile(dirFd: dirFd, name: name, expected: expected)
      defer { close(fd) }
      var opened = stat()
      guard fstat(fd, &opened) == 0 else { throw Failure.unreadable }

      let isSkillMarkdown =
        relPathBytes == skillMarkdownNameBytes
        || relPathBytes == expectedSkillSymlink?.trace.resolvedPathBytes
      if isSkillMarkdown, skillMdBytes != nil {
        throw Failure.unreadable
      }
      var hasher = SHA256()
      var fileBytes = 0
      var captured = Data()

      try readChunks(fd: fd) { chunk, count in
        remainingBudget -= count
        totalReadBytes += count
        guard totalReadBytes <= Limits.maxSkillTotalBytes else { throw Failure.skillTooLarge }
        if isSkillMarkdown {
          guard captured.count + count <= Limits.maxMarkdownBytes else {
            throw Failure.fileTooLarge
          }
        }
        guard remainingBudget >= 0 else { throw LayerBudgetExceeded() }
        fileBytes += count
        chunk.withUnsafeBytes { raw in
          hasher.update(
            bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: count))
        }
        if isSkillMarkdown {
          captured.append(chunk, count: count)
        }
      }

      if isSkillMarkdown {
        skillMdBytes = captured
        capturedSkillFileId = HarnessPOSIXFileID(opened)
      }
      entries.append(
        .file(
          pathBytes: relPathBytes,
          size: fileBytes,
          sha256Hex: sha256Hex(hasher.finalize()),
          executable: (opened.st_mode & 0o111) != 0
        ))
    }
  }

  /// 全実ディレクトリの包含辺＋ディレクトリ symlink 辺に対する反復 3 色 DFS で閉路を検出する。
  private static func hasDirectoryCycle(
    vertices: [HarnessPOSIXFileID], edges: [HarnessPOSIXFileID: [HarnessPOSIXFileID]]
  ) -> Bool {
    var color: [HarnessPOSIXFileID: UInt8] = [:]
    color.reserveCapacity(vertices.count)
    for start in vertices where color[start] == nil {
      color[start] = 1
      var stack: [(node: HarnessPOSIXFileID, nextIndex: Int)] = [(start, 0)]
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
