import Darwin
import Foundation

/// POSIX FD 相対読込・`RESOLVE_BENEATH` 相当の逐次 symlink 解決・ストリーム SHA-256 を提供する。
enum HarnessFileConfinement {
  enum Limits {
    static let maxMarkdownBytes = 1_048_576
    static let maxFrontmatterBytes = 65_536
    static let maxFrontmatterKeys = 64
    static let maxEntryDiagnostics = 64
    static let maxSequenceItems = 1_024
    static let maxSkillTotalBytes = 16_777_216
    static let maxSkillLayerTotalBytes = 67_108_864
    static let maxRoleLayerTotalBytes = 16_777_216
    static let maxSkillEntries = 1_024
    static let maxSkillDepth = 32
    static let maxLayerRawEntries = 4_096
    static let maxLayerCandidates = 512
    static let maxSymlinkHops = 40
    static let maxSymlinkExpandedComponents = 1_024
    static let maxSymlinkTargetBytes = 4_096
    static let maxDirectoryStackDepth = 64
    static let maxExactCaseScanEntries = 16_384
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

  struct LayerBudgetExceeded: Error {}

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

    func closeFd() {
      switch self {
      case .regularFile(let fd, _, _), .directory(let fd, _, _):
        close(fd)
      }
    }
  }

  struct SymlinkResolutionTrace {
    var resolvedPathBytes: [UInt8] = []
    var traversedDirectories: Set<[UInt8]> = []
    var traversedSymlinks: [(pathBytes: [UInt8], targetBytes: [UInt8])] = []
  }

  struct ConfinedFileResult: Equatable, Sendable {
    let data: Data
    let digestSHA256: String
  }

  struct SkillReadResult: Equatable, Sendable {
    let skillMarkdownData: Data
    let digestSHA256: String
  }
}

extension HarnessFileConfinement {
  /// `..` の事前畳み込みを行わず、開いた実ディレクトリ FD スタック上で左から 1 成分ずつ symlink を展開する。
  static func resolveBeneath(
    boundaryFd: Int32,
    startRelativeDir: [String],
    target: String,
    exactCase: Bool = false,
    initialHops: Int = 0
  ) throws -> ResolvedTarget {
    let request = ResolutionRequest(
      boundaryFd: boundaryFd,
      startRelativeDir: startRelativeDir,
      target: target,
      exactCase: exactCase,
      initialHops: initialHops,
      recordTrace: false
    )
    return try runResolution(request).target
  }

  /// `SKILL.md` symlink 照合用に、経由した全実ディレクトリ・全中間 symlink・到達先実パスを記録して解決する。
  static func resolveTracedBeneath(
    boundaryFd: Int32,
    target: String,
    initialHops: Int = 0
  ) throws -> (target: ResolvedTarget, trace: SymlinkResolutionTrace) {
    let request = ResolutionRequest(
      boundaryFd: boundaryFd,
      startRelativeDir: [],
      target: target,
      exactCase: false,
      initialHops: initialHops,
      recordTrace: true
    )
    let result = try runResolution(request)
    guard let trace = result.trace else { throw Failure.unreadable }
    return (result.target, trace)
  }

  private struct ResolutionRequest {
    let boundaryFd: Int32
    let startRelativeDir: [String]
    let target: String
    let exactCase: Bool
    let initialHops: Int
    let recordTrace: Bool
  }

  private static func runResolution(
    _ request: ResolutionRequest
  ) throws -> (target: ResolvedTarget, trace: SymlinkResolutionTrace?) {
    try validateRelativeTargetString(request.target)
    var dirStack = try openInitialDirectoryStack(
      boundaryFd: request.boundaryFd, relative: request.startRelativeDir)
    defer {
      for fd in dirStack.dropFirst() { close(fd) }
    }

    var state = try ResolutionState(
      target: request.target,
      initialHops: request.initialHops,
      startPathStack: request.startRelativeDir.map { Array($0.utf8) },
      recordTrace: request.recordTrace
    )
    while let comp = state.queue.popLast() {
      if let finalTarget = try stepResolution(
        component: comp, exactCase: request.exactCase, dirStack: &dirStack, state: &state)
      {
        return (finalTarget, state.trace)
      }
    }
    let directory = try finishDirectoryResolution(
      dirStack: &dirStack, boundaryFd: request.boundaryFd)
    return (directory, state.trace)
  }

  private struct ResolutionState {
    var queue: [String]
    var mustBeDirectory: Bool
    var hops: Int
    var totalExpanded: Int
    var pathStack: [[UInt8]]
    var trace: SymlinkResolutionTrace?

    init(
      target: String, initialHops: Int, startPathStack: [[UInt8]], recordTrace: Bool
    ) throws {
      let utf8 = target.utf8
      let rawParts = utf8.split(separator: 0x2F, omittingEmptySubsequences: false)
      guard rawParts.count <= Limits.maxSymlinkExpandedComponents else {
        throw Failure.symlinkLoop
      }
      self.queue = try Self.decodeReversedComponents(rawParts)
      self.mustBeDirectory = utf8.last == 0x2F
      self.hops = initialHops
      self.totalExpanded = rawParts.count
      self.pathStack = startPathStack
      self.trace = recordTrace ? SymlinkResolutionTrace() : nil
    }

    mutating func expandSymlink(_ linkTarget: String) throws {
      hops += 1
      guard hops <= Limits.maxSymlinkHops else { throw Failure.symlinkLoop }
      let utf8 = linkTarget.utf8
      if utf8.last == 0x2F, queue.isEmpty {
        mustBeDirectory = true
      }
      let rawParts = utf8.split(separator: 0x2F, omittingEmptySubsequences: false)
      totalExpanded += rawParts.count
      guard totalExpanded <= Limits.maxSymlinkExpandedComponents else {
        throw Failure.symlinkLoop
      }
      queue.append(contentsOf: try Self.decodeReversedComponents(rawParts))
    }

    func joinedRelativePath(appending last: [UInt8]) -> [UInt8] {
      var bytes: [UInt8] = []
      for segment in pathStack {
        if !bytes.isEmpty { bytes.append(0x2F) }
        bytes.append(contentsOf: segment)
      }
      if !bytes.isEmpty { bytes.append(0x2F) }
      bytes.append(contentsOf: last)
      return bytes
    }

    private static func decodeReversedComponents(
      _ rawParts: [Substring.UTF8View]
    ) throws -> [String] {
      var result: [String] = []
      result.reserveCapacity(rawParts.count)
      for slice in rawParts.reversed() where !slice.isEmpty {
        guard let part = String(validating: slice, as: UTF8.self) else {
          throw Failure.invalidUTF8Path
        }
        result.append(part)
      }
      return result
    }
  }

  private static func stepResolution(
    component: String,
    exactCase: Bool,
    dirStack: inout [Int32],
    state: inout ResolutionState
  ) throws -> ResolvedTarget? {
    let compBytes = component.utf8
    guard !compBytes.contains(0x2F), !compBytes.contains(0) else {
      throw Failure.symlinkTargetInvalid
    }
    if compBytes.isEmpty || compBytes.elementsEqual([0x2E]) { return nil }
    if compBytes.elementsEqual([0x2E, 0x2E]) {
      guard dirStack.count > 1 else { throw Failure.symlinkEscape }
      close(dirStack.removeLast())
      if !state.pathStack.isEmpty { state.pathStack.removeLast() }
      return nil
    }
    let currentFd = dirStack[dirStack.count - 1]
    var st = stat()
    guard fstatat(currentFd, component, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw mapErrno(errno, whenSymlink: state.hops > 0)
    }
    if exactCase, state.hops == 0,
      try !hasExactDirectoryEntry(dirFd: currentFd, name: component, stat: st)
    {
      throw Failure.notFound
    }
    let mode = st.st_mode & S_IFMT
    if mode == S_IFLNK {
      try stepSymlink(dirFd: currentFd, component: component, stat: st, state: &state)
      return nil
    }
    if !state.queue.isEmpty || state.mustBeDirectory {
      try stepDirectory(
        dirFd: currentFd, component: component, stat: st, dirStack: &dirStack, state: &state)
      return nil
    }
    return try stepFinalTarget(dirFd: currentFd, component: component, stat: st, state: &state)
  }

  private static func stepSymlink(
    dirFd: Int32, component: String, stat st: stat, state: inout ResolutionState
  ) throws {
    let linkBytes = try readlinkatBytes(dirFd: dirFd, name: component)
    if state.trace != nil {
      let actual = try resolveActualEntryNameBytes(
        dirFd: dirFd, name: component, stat: st, maxEntries: Limits.maxSkillEntries)
      let pathBytes = state.joinedRelativePath(appending: actual)
      state.trace?.traversedSymlinks.append((pathBytes: pathBytes, targetBytes: linkBytes))
    }
    let linkTarget = try decodeRelativeLinkTarget(linkBytes)
    try state.expandSymlink(linkTarget)
  }

  private static func stepDirectory(
    dirFd: Int32, component: String, stat st: stat,
    dirStack: inout [Int32], state: inout ResolutionState
  ) throws {
    guard (st.st_mode & S_IFMT) == S_IFDIR else { throw Failure.notADirectory }
    guard dirStack.count < Limits.maxDirectoryStackDepth else { throw Failure.symlinkLoop }
    let nextFd = try openVerifiedDirectory(dirFd: dirFd, name: component, expected: st)
    if state.trace != nil {
      do {
        let actual = try resolveActualEntryNameBytes(
          dirFd: dirFd, name: component, stat: st, maxEntries: Limits.maxSkillEntries)
        let pathBytes = state.joinedRelativePath(appending: actual)
        state.pathStack.append(actual)
        state.trace?.traversedDirectories.insert(pathBytes)
      } catch {
        close(nextFd)
        throw error
      }
    }
    dirStack.append(nextFd)
  }

  private static func stepFinalTarget(
    dirFd: Int32, component: String, stat st: stat, state: inout ResolutionState
  ) throws -> ResolvedTarget {
    let resolved = try openFinalTarget(dirFd: dirFd, name: component, stat: st)
    if state.trace != nil {
      do {
        let actual = try resolveActualEntryNameBytes(
          dirFd: dirFd, name: component, stat: resolved.stat, maxEntries: Limits.maxSkillEntries)
        let resolvedPath = state.joinedRelativePath(appending: actual)
        state.trace?.resolvedPathBytes = resolvedPath
      } catch {
        resolved.closeFd()
        throw error
      }
    }
    return resolved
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
      resultFd = try cloneDirectoryFd(boundaryFd)
    }
    var st = stat()
    guard fstat(resultFd, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
      close(resultFd)
      throw Failure.unreadable
    }
    return .directory(fd: resultFd, fileId: FileId(st), stat: st)
  }

  private static func validateRelativeTargetString(_ target: String) throws {
    let utf8 = target.utf8
    let count = utf8.count
    guard count > 0, count < Limits.maxSymlinkTargetBytes, !utf8.contains(0) else {
      throw Failure.symlinkTargetInvalid
    }
    if utf8.first == 0x2F { throw Failure.symlinkEscape }
  }
}
