import Darwin
import Foundation

extension HarnessAdapterPathValidator {
  struct ResolvedTarget {
    let components: [String]
    let mode: mode_t
    let dirID: HarnessPOSIXFileID
  }

  struct ResolutionLimits {
    let maxHops: Int
    let maxTargetBytes: Int
    let maxTotalSteps: Int
  }

  private struct ResolutionState {
    var pending: [String]
    var resolved: [String] = []
    var dirIDStack: [HarnessPOSIXFileID]
    var currentFD: Int32
    var hops = 0
    var lastMode: mode_t = S_IFDIR
  }

  /// 単一 `currentFD` を維持したまま要素単位に symlink を解決し、`..` 時は `dirIDStack` で親同一性を照合する。
  static func resolveComponentByComponent(
    _ initialComponents: [String],
    rootFD: Int32,
    rootID: HarnessPOSIXFileID,
    limits: ResolutionLimits,
    remainingSteps: inout Int,
    checkCancellation: Bool = true
  ) throws -> ResolvedTarget {
    let initialFD = HarnessPOSIXConfinement.dupCloexec(rootFD)
    guard initialFD >= 0 else {
      throw PathResolutionError.ioFailure(
        "ディレクトリ記述子の複製に失敗しました（\(String(cString: strerror(errno)))）")
    }
    var state = ResolutionState(
      pending: Array(initialComponents.reversed()),
      dirIDStack: [rootID],
      currentFD: initialFD
    )
    defer {
      if state.currentFD >= 0 { Darwin.close(state.currentFD) }
    }

    while let comp = state.pending.popLast() {
      if checkCancellation { try Task.checkCancellation() }
      guard remainingSteps > 0 else {
        throw PathResolutionError.resolutionLimitExceeded(limits.maxTotalSteps)
      }
      remainingSteps -= 1
      try advanceResolution(comp, state: &state, limits: limits)
    }
    return ResolvedTarget(
      components: state.resolved,
      mode: state.lastMode,
      dirID: state.dirIDStack.last ?? rootID
    )
  }

  private static func advanceResolution(
    _ comp: String,
    state: inout ResolutionState,
    limits: ResolutionLimits
  ) throws {
    if isDotUTF8(comp) { return }
    if isDotDotUTF8(comp) {
      try stepToParent(state: &state)
      return
    }

    var st = stat()
    guard fstatat(state.currentFD, comp, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      let code = errno
      let probePath = (state.resolved + [comp]).joined(separator: "/")
      throw classifyStatError(code, path: probePath, viaSymlink: state.hops > 0)
    }
    let fileType = st.st_mode & S_IFMT
    if fileType == S_IFLNK {
      state.hops += 1
      guard state.hops <= limits.maxHops else {
        throw PathResolutionError.tooManySymlinkHops(limits.maxHops)
      }
      let probePath = (state.resolved + [comp]).joined(separator: "/")
      let target = try readRelativeSymlinkTarget(
        parentFD: state.currentFD, name: comp, displayPath: probePath,
        maxBytes: limits.maxTargetBytes)
      // POSIX `dir/` ≡ `dir/.`: 末尾 `/` は後続 `"."` として積み、通常ファイルへの末尾 `/` のみ拒否する。
      if target.trailingSlash { state.pending.append(".") }
      for seg in target.segments.reversed() { state.pending.append(seg) }
      return
    }
    if fileType == S_IFDIR {
      try stepIntoDirectory(comp, initialStat: st, state: &state)
      return
    }
    guard state.pending.isEmpty else {
      let probePath = (state.resolved + [comp]).joined(separator: "/")
      throw PathResolutionError.notADirectory(path: probePath, viaSymlink: state.hops > 0)
    }
    state.resolved.append(comp)
    state.lastMode = st.st_mode
  }

  private static func stepToParent(state: inout ResolutionState) throws {
    guard !state.resolved.isEmpty, state.dirIDStack.count >= 2 else {
      throw PathResolutionError.escapedRoot(viaSymlink: state.hops > 0)
    }
    let expectedParentID = state.dirIDStack[state.dirIDStack.count - 2]
    let parentFD = openat(state.currentFD, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard parentFD >= 0 else {
      let code = errno
      let parentPath = state.resolved.dropLast().joined(separator: "/")
      throw classifyDirectoryOpenError(code, path: parentPath)
    }
    var st = stat()
    guard fstat(parentFD, &st) == 0 else {
      let code = errno
      Darwin.close(parentFD)
      throw PathResolutionError.ioFailure(
        "親ディレクトリの属性取得に失敗しました（\(String(cString: strerror(code)))）")
    }
    guard HarnessPOSIXFileID(st) == expectedParentID else {
      Darwin.close(parentFD)
      throw PathResolutionError.escapedRoot(viaSymlink: state.hops > 0)
    }
    Darwin.close(state.currentFD)
    state.currentFD = parentFD
    state.resolved.removeLast()
    state.dirIDStack.removeLast()
    state.lastMode = S_IFDIR
  }

  private static func stepIntoDirectory(
    _ comp: String,
    initialStat: stat,
    state: inout ResolutionState
  ) throws {
    if state.pending.isEmpty {
      state.resolved.append(comp)
      state.dirIDStack.append(HarnessPOSIXFileID(initialStat))
      state.lastMode = initialStat.st_mode
      return
    }
    let nextFD = openat(state.currentFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard nextFD >= 0 else {
      let code = errno
      let probePath = (state.resolved + [comp]).joined(separator: "/")
      throw classifyDirectoryOpenError(code, path: probePath)
    }
    var nextStat = stat()
    guard fstat(nextFD, &nextStat) == 0 else {
      let code = errno
      Darwin.close(nextFD)
      throw PathResolutionError.ioFailure(
        "ディレクトリの属性取得に失敗しました（\(String(cString: strerror(code)))）")
    }
    Darwin.close(state.currentFD)
    state.currentFD = nextFD
    state.resolved.append(comp)
    state.dirIDStack.append(HarnessPOSIXFileID(nextStat))
    state.lastMode = nextStat.st_mode
  }

  private static func readRelativeSymlinkTarget(
    parentFD: Int32,
    name: String,
    displayPath: String,
    maxBytes: Int
  ) throws -> (segments: [String], trailingSlash: Bool) {
    var buffer = [CChar](repeating: 0, count: maxBytes + 2)
    let length = readlinkat(parentFD, name, &buffer, maxBytes + 1)
    if length < 0 {
      throw classifyReadlinkError(errno, path: displayPath)
    }
    guard length > 0, length <= maxBytes else {
      throw PathResolutionError.invalidSymlinkTarget(
        path: displayPath, detail: "シンボリックリンク先の長さが不正です")
    }
    guard let target = String(validating: buffer[0..<length], as: UTF8.self) else {
      throw PathResolutionError.invalidSymlinkTarget(
        path: displayPath, detail: "シンボリックリンク先が不正 UTF-8 です")
    }
    return try parseRelativeSymlinkTarget(target, contextPath: displayPath)
  }
}
