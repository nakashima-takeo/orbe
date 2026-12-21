import Darwin
import Foundation

/// POSIX FD 相対読込・`RESOLVE_BENEATH` 相当の逐次 symlink 解決・ストリーム SHA-256 を提供する。
enum HarnessFileConfinement {
  enum Limits {
    static let maxMarkdownBytes = 1_048_576
    static let maxFrontmatterBytes = 65_536
    static let maxFrontmatterKeys = 64
    static let maxEntryDiagnostics = 64
    static let maxLayerRawEntries = 4_096
    static let maxLayerCandidates = 512
    static let maxSymlinkHops = 40
    static let maxSymlinkExpandedComponents = 1_024
    static let maxSymlinkTargetBytes = 4_096
    static let maxDirectoryStackDepth = 64
    static let maxExactCaseScanEntries = 16_384
    static let streamBufferSize = 65_536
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
    case fileTooLarge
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
    /// `entryPath` は最終成分を初めて辿った時点の親ディレクトリの実体パスと成分名を連結したもの（最終成分自身の
    /// シンボリックリンクを剥がさない）。
    case regularFile(fd: Int32, fileId: HarnessPOSIXFileID, stat: stat, entryPath: String)
    case directory(fd: Int32, fileId: HarnessPOSIXFileID, stat: stat)
  }

  struct ConfinedFileResult: Equatable, Sendable {
    let data: Data
    let digestSHA256: String
  }
}

extension HarnessFileConfinement {
  /// `..` の事前畳み込みを行わず、開いた実ディレクトリ FD スタック上で左から 1 成分ずつ symlink を展開する。
  /// `onStep` は成分を 1 つ処理する直前に呼ばれ、投げたエラーで解決を打ち切る。
  static func resolveBeneath(
    boundaryFd: Int32,
    target: String,
    exactCase: Bool = false,
    onStep: () throws -> Void = {}
  ) throws -> ResolvedTarget {
    try validateRelativeTargetString(target)
    var dirStack = [boundaryFd]
    defer {
      for fd in dirStack.dropFirst() { close(fd) }
    }

    var state = try ResolutionState(target: target)
    while let comp = state.queue.popLast() {
      try onStep()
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
    var entryPath: String?

    init(target: String) throws {
      let utf8 = target.utf8
      let rawParts = utf8.split(separator: 0x2F, omittingEmptySubsequences: false)
      guard rawParts.count <= Limits.maxSymlinkExpandedComponents else {
        throw Failure.symlinkLoop
      }
      self.queue = try Self.decodeReversedComponents(rawParts)
      self.mustBeDirectory = utf8.last == 0x2F
      self.hops = 0
      self.totalExpanded = rawParts.count
    }

    /// 最終成分の位置に初めて着いたときだけ、親ディレクトリの実体パスと成分名を記録する。
    mutating func recordEntryPathIfFinal(component: String, parentFd: Int32) throws {
      guard entryPath == nil, queue.isEmpty, !mustBeDirectory else { return }
      guard let parentPath = HarnessPOSIXConfinement.resolvedPath(forFD: parentFd) else {
        throw Failure.unreadable
      }
      entryPath = (parentPath as NSString).appendingPathComponent(component)
    }

    func recordedEntryPath() throws -> String {
      guard let entryPath else { throw Failure.unreadable }
      return entryPath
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
    try state.recordEntryPathIfFinal(component: component, parentFd: currentFd)
    let mode = st.st_mode & S_IFMT
    if mode == S_IFLNK {
      let linkBytes = try readlinkatBytes(dirFd: currentFd, name: component)
      try state.expandSymlink(try decodeRelativeLinkTarget(linkBytes))
      return nil
    }
    if !state.queue.isEmpty || state.mustBeDirectory {
      guard mode == S_IFDIR else { throw Failure.notADirectory }
      guard dirStack.count < Limits.maxDirectoryStackDepth else { throw Failure.symlinkLoop }
      dirStack.append(try openVerifiedDirectory(dirFd: currentFd, name: component, expected: st))
      return nil
    }
    return try openFinalTarget(
      dirFd: currentFd, name: component, stat: st, entryPath: try state.recordedEntryPath())
  }

  private static func openFinalTarget(
    dirFd: Int32, name: String, stat st: stat, entryPath: String
  ) throws -> ResolvedTarget {
    switch st.st_mode & S_IFMT {
    case S_IFREG:
      let fd = try openVerifiedRegularFile(dirFd: dirFd, name: name, expected: st)
      var opened = stat()
      guard fstat(fd, &opened) == 0 else {
        close(fd)
        throw Failure.unreadable
      }
      return .regularFile(
        fd: fd, fileId: HarnessPOSIXFileID(opened), stat: opened, entryPath: entryPath)
    case S_IFDIR:
      let fd = try openVerifiedDirectory(dirFd: dirFd, name: name, expected: st)
      var opened = stat()
      guard fstat(fd, &opened) == 0 else {
        close(fd)
        throw Failure.unreadable
      }
      return .directory(fd: fd, fileId: HarnessPOSIXFileID(opened), stat: opened)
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
    return .directory(fd: resultFd, fileId: HarnessPOSIXFileID(st), stat: st)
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
