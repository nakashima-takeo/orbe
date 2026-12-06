import Darwin
import Foundation

/// POSIX FD 相対読込・`RESOLVE_BENEATH` 相当の逐次 symlink 解決・ストリーム SHA-256 を提供する。
enum HarnessFileConfinement {
  enum Limits {
    static let maxMarkdownBytes = 1_048_576
    static let maxFrontmatterBytes = 65_536
    static let maxSequenceItems = 1_024
    static let maxSkillTotalBytes = 16_777_216
    static let maxSkillEntries = 1_024
    static let maxSkillDepth = 32
    static let maxLayerRawEntries = 4_096
    static let maxLayerCandidates = 512
    static let maxSymlinkHops = 40
    static let maxSymlinkExpandedComponents = 1_024
    static let maxSymlinkTargetBytes = 4_096
    static let maxDirectoryStackDepth = 64
    static let streamBufferSize = 65_536
  }

  struct FileId: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ st: stat) {
      self.device = st.st_dev
      self.inode = st.st_ino
    }
  }

  enum Failure: Error, Equatable, Sendable {
    case notFound
    case notADirectory
    case notARegularFile
    case unsupportedFileType
    case symlinkRejected
    case symlinkEscape
    case symlinkLoop
    case symlinkTargetInvalid
    case brokenSymlink
    case missingSkillFile
    case fileTooLarge
    case skillTooLarge
    case skillTooManyEntries
    case skillDepthExceeded
    case invalidUTF8Path
    case permissionDenied
    case unreadable
  }

  enum DirectoryOpenOutcome {
    case opened(Int32)
    case absent
    case failed(Failure)
  }

  enum ResolvedTarget {
    case regularFile(fd: Int32, fileId: FileId, stat: stat)
    case directory(fd: Int32, fileId: FileId, stat: stat)
  }

  struct ConfinedFileResult: Equatable, Sendable {
    let data: Data
    let digestSHA256: String
  }

  struct SkillReadResult: Equatable, Sendable {
    let skillMarkdownData: Data
    let digestSHA256: String
  }

  /// `..` の事前畳み込みを行わず、開いた実ディレクトリ FD スタック上で左から 1 成分ずつ symlink を展開する。
  static func resolveBeneath(
    boundaryFd: Int32,
    startRelativeDir: [String],
    target: String,
    exactCase: Bool = false,
    initialHops: Int = 0
  ) throws -> ResolvedTarget {
    try validateRelativeTargetString(target)
    var dirStack = try openInitialDirectoryStack(boundaryFd: boundaryFd, relative: startRelativeDir)
    defer {
      for fd in dirStack.dropFirst() { close(fd) }
    }

    var state = try ResolutionState(target: target, initialHops: initialHops)
    while let comp = state.queue.popLast() {
      if let finalTarget = try stepResolution(
        component: comp, exactCase: exactCase, dirStack: &dirStack, state: &state)
      {
        return finalTarget
      }
    }
    return try finishDirectoryResolution(dirStack: &dirStack, boundaryFd: boundaryFd)
  }

  private struct ResolutionState {
    var queue: [String]
    var mustBeDirectory: Bool
    var hops: Int
    var totalExpanded: Int

    init(target: String, initialHops: Int) throws {
      let rawParts = target.split(separator: "/", omittingEmptySubsequences: false)
      guard rawParts.count <= Limits.maxSymlinkExpandedComponents else {
        throw Failure.symlinkLoop
      }
      self.queue = rawParts.filter { !$0.isEmpty }.reversed().map(String.init)
      self.mustBeDirectory = target.hasSuffix("/")
      self.hops = initialHops
      self.totalExpanded = rawParts.count
    }

    mutating func expandSymlink(_ linkTarget: String) throws {
      hops += 1
      guard hops <= Limits.maxSymlinkHops else { throw Failure.symlinkLoop }
      if linkTarget.hasSuffix("/"), queue.isEmpty {
        mustBeDirectory = true
      }
      let rawParts = linkTarget.split(separator: "/", omittingEmptySubsequences: false)
      totalExpanded += rawParts.count
      guard totalExpanded <= Limits.maxSymlinkExpandedComponents else {
        throw Failure.symlinkLoop
      }
      for part in rawParts.reversed() where !part.isEmpty {
        queue.append(String(part))
      }
    }
  }

  private static func stepResolution(
    component: String,
    exactCase: Bool,
    dirStack: inout [Int32],
    state: inout ResolutionState
  ) throws -> ResolvedTarget? {
    if component.isEmpty || component == "." { return nil }
    if component == ".." {
      guard dirStack.count > 1 else { throw Failure.symlinkEscape }
      close(dirStack.removeLast())
      return nil
    }
    let currentFd = dirStack[dirStack.count - 1]
    if exactCase, try !hasExactDirectoryEntry(dirFd: currentFd, name: component) {
      throw state.hops > 0 ? Failure.brokenSymlink : Failure.notFound
    }
    var st = stat()
    guard fstatat(currentFd, component, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw mapErrno(errno, whenSymlink: state.hops > 0)
    }
    let mode = st.st_mode & S_IFMT
    if mode == S_IFLNK {
      let linkBytes = try readlinkatBytes(dirFd: currentFd, name: component)
      let linkTarget = try decodeRelativeLinkTarget(linkBytes)
      try state.expandSymlink(linkTarget)
      return nil
    }
    if !state.queue.isEmpty || state.mustBeDirectory {
      guard mode == S_IFDIR else { throw Failure.notADirectory }
      guard dirStack.count < Limits.maxDirectoryStackDepth else { throw Failure.symlinkLoop }
      dirStack.append(try openVerifiedDirectory(dirFd: currentFd, name: component, expected: st))
      return nil
    }
    return try openFinalTarget(dirFd: currentFd, name: component, stat: st)
  }

  private static func openInitialDirectoryStack(
    boundaryFd: Int32, relative: [String]
  ) throws -> [Int32] {
    var stack = [boundaryFd]
    do {
      for component in relative {
        guard stack.count < Limits.maxDirectoryStackDepth else { throw Failure.symlinkLoop }
        let currentFd = stack[stack.count - 1]
        var st = stat()
        guard fstatat(currentFd, component, &st, AT_SYMLINK_NOFOLLOW) == 0,
          (st.st_mode & S_IFMT) == S_IFDIR
        else { throw Failure.unreadable }
        stack.append(try openVerifiedDirectory(dirFd: currentFd, name: component, expected: st))
      }
      return stack
    } catch {
      for fd in stack.dropFirst() { close(fd) }
      throw error
    }
  }

  private static func openFinalTarget(
    dirFd: Int32, name: String, stat st: stat
  ) throws -> ResolvedTarget {
    switch st.st_mode & S_IFMT {
    case S_IFREG:
      let fd = try openVerifiedRegularFile(dirFd: dirFd, name: name, expected: st)
      var opened = stat()
      guard fstat(fd, &opened) == 0 else {
        close(fd)
        throw Failure.unreadable
      }
      return .regularFile(fd: fd, fileId: FileId(opened), stat: opened)
    case S_IFDIR:
      let fd = try openVerifiedDirectory(dirFd: dirFd, name: name, expected: st)
      var opened = stat()
      guard fstat(fd, &opened) == 0 else {
        close(fd)
        throw Failure.unreadable
      }
      return .directory(fd: fd, fileId: FileId(opened), stat: opened)
    default:
      throw Failure.unsupportedFileType
    }
  }

  private static func finishDirectoryResolution(
    dirStack: inout [Int32], boundaryFd: Int32
  ) throws -> ResolvedTarget {
    let resultFd: Int32
    if dirStack.count > 1 {
      resultFd = dirStack.removeLast()
    } else {
      let dupFd = fcntl(boundaryFd, F_DUPFD_CLOEXEC, 0)
      guard dupFd >= 0 else { throw Failure.unreadable }
      resultFd = dupFd
    }
    var st = stat()
    guard fstat(resultFd, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
      close(resultFd)
      throw Failure.unreadable
    }
    return .directory(fd: resultFd, fileId: FileId(st), stat: st)
  }

  private static func validateRelativeTargetString(_ target: String) throws {
    let count = target.utf8.count
    guard count > 0, count < Limits.maxSymlinkTargetBytes, !target.contains("\0") else {
      throw Failure.symlinkTargetInvalid
    }
    if target.hasPrefix("/") { throw Failure.symlinkEscape }
  }
}
