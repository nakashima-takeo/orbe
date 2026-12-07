import Darwin
import Foundation

extension HarnessAdapterPathValidator {
  private struct ScannedSymlink {
    let parentID: DirectoryID
    let components: [String]
  }

  private struct TreeScanResult {
    var directoryEdges: [DirectoryID: Set<DirectoryID>]
    var symlinks: [ScannedSymlink] = []

    init(rootID: DirectoryID) {
      self.directoryEdges = [rootID: []]
    }
  }

  private struct ResolvedTarget {
    let components: [String]
    let mode: mode_t
    let dirID: DirectoryID
  }

  private struct ResolutionState {
    var pending: [String]
    var resolved: [String] = []
    var dirIDStack: [DirectoryID]
    var hops = 0
    var lastMode: mode_t = S_IFDIR
  }

  /// `rootDir` 配下の全シンボリックリンクについて、要素単位の展開追跡（ホップ上限・絶対パス/脱出/ぶら下がり拒否）、
  /// `realpath(3)` 厳密包含、および `(st_dev, st_ino)` ベースの 3 色 DFS 閉路検査を行う。
  static func validateSymlinks(
    under rootDir: URL,
    maxHops: Int = defaultMaxSymlinkHops,
    maxTargetBytes: Int = defaultMaxSymlinkTargetBytes
  ) throws {
    let rootFD = Darwin.open(rootDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard rootFD >= 0 else {
      throw classifyRootOpenError(errno)
    }
    defer { Darwin.close(rootFD) }

    var rootStat = stat()
    guard fstat(rootFD, &rootStat) == 0 else {
      throw PathResolutionError.ioFailure(
        "展開先ルートの属性取得に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard let realRoot = canonicalPath(ofFD: rootFD) else {
      throw PathResolutionError.ioFailure("展開先ルートの実体パスを解決できません")
    }

    let rootID = DirectoryID(rootStat)
    var scan = TreeScanResult(rootID: rootID)
    try scanDirectoryTree(rootFD: rootFD, rootID: rootID, result: &scan)

    for symlink in scan.symlinks {
      try Task.checkCancellation()
      let resolved = try resolveComponentByComponent(
        symlink.components,
        rootFD: rootFD,
        rootID: rootID,
        maxHops: maxHops,
        maxTargetBytes: maxTargetBytes
      )
      guard !resolved.components.isEmpty else {
        throw PathResolutionError.pointsToRoot
      }
      let relPath = symlink.components.joined(separator: "/")
      let linkPath = joinPath(root: realRoot, relative: relPath)
      let realTarget = try resolveCanonicalTarget(linkPath, displayPath: relPath, viaSymlink: true)
      guard isStrictlyInside(realPath: realTarget, realRoot: realRoot) else {
        throw PathResolutionError.outsideBoundary(path: relPath, viaSymlink: true)
      }
      if (resolved.mode & S_IFMT) == S_IFDIR {
        scan.directoryEdges[symlink.parentID, default: []].insert(resolved.dirID)
      }
    }

    try assertAcyclic(directoryEdges: scan.directoryEdges)
  }

  /// 単一の相対パスについて、要素単位の symlink 追跡と `realpath(3)` 厳密包含を検証して実体パスと `st_mode` を返す。
  static func resolveContainedRegularFile(
    components: [String],
    rootFD: Int32,
    realRoot: String,
    maxHops: Int = defaultMaxSymlinkHops
  ) throws -> (realPath: String, mode: mode_t) {
    var rootStat = stat()
    guard fstat(rootFD, &rootStat) == 0 else {
      throw PathResolutionError.ioFailure(
        "ルートの属性取得に失敗しました（\(String(cString: strerror(errno)))）")
    }
    let relPath = components.joined(separator: "/")
    let resolved = try resolveComponentByComponent(
      components,
      rootFD: rootFD,
      rootID: DirectoryID(rootStat),
      maxHops: maxHops,
      maxTargetBytes: defaultMaxSymlinkTargetBytes
    )
    guard !resolved.components.isEmpty, (resolved.mode & S_IFMT) == S_IFREG else {
      throw PathResolutionError.notARegularFile(path: relPath)
    }
    let candidatePath = joinPath(root: realRoot, relative: relPath)
    let realTarget = try resolveCanonicalTarget(
      candidatePath, displayPath: relPath, viaSymlink: false)
    guard isStrictlyInside(realPath: realTarget, realRoot: realRoot) else {
      throw PathResolutionError.outsideBoundary(path: relPath, viaSymlink: false)
    }
    var st = stat()
    guard stat(realTarget, &st) == 0 else {
      throw classifyStatError(errno, path: relPath, viaSymlink: false)
    }
    guard (st.st_mode & S_IFMT) == S_IFREG else {
      throw PathResolutionError.notARegularFile(path: relPath)
    }
    return (realTarget, st.st_mode)
  }

  static func listDirectoryNames(dirFD: Int32) throws -> [String] {
    let dupFD = dup(dirFD)
    guard dupFD >= 0 else {
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ記述子の複製に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard let dir = fdopendir(dupFD) else {
      let code = errno
      Darwin.close(dupFD)
      throw HarnessAdapterError.ioFailure(
        "ディレクトリの列挙開始に失敗しました（\(String(cString: strerror(code)))）")
    }
    defer { closedir(dir) }
    rewinddir(dir)

    var names: [String] = []
    while true {
      errno = 0
      guard let entry = readdir(dir) else {
        if errno != 0 {
          throw HarnessAdapterError.ioFailure(
            "ディレクトリの列挙に失敗しました（\(String(cString: strerror(errno)))）")
        }
        break
      }
      var nameBuf = entry.pointee.d_name
      let capacity = MemoryLayout.size(ofValue: nameBuf)
      let name = withUnsafePointer(to: &nameBuf) {
        $0.withMemoryRebound(to: UInt8.self, capacity: capacity) { bytes in
          let raw = UnsafeBufferPointer(start: bytes, count: capacity)
          let length = raw.firstIndex(of: 0) ?? capacity
          return String(bytes: raw[0..<length], encoding: .utf8) ?? String(cString: bytes)
        }
      }
      if isDotUTF8(name) || isDotDotUTF8(name) { continue }
      names.append(name)
    }
    return names
  }

  private static func scanDirectoryTree(
    rootFD: Int32,
    rootID: DirectoryID,
    result: inout TreeScanResult
  ) throws {
    var stack: [(components: [String], dirID: DirectoryID)] = [([], rootID)]
    while let current = stack.popLast() {
      try Task.checkCancellation()
      let dirFD = try openRelativeDirectory(rootFD: rootFD, components: current.components[...])
      defer { Darwin.close(dirFD) }

      let childNames = try listNamesForResolution(dirFD: dirFD)
      result.directoryEdges[current.dirID] = result.directoryEdges[current.dirID] ?? []

      for name in childNames {
        var st = stat()
        let nextComponents = current.components + [name]
        guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
          throw classifyStatError(
            errno, path: nextComponents.joined(separator: "/"), viaSymlink: false)
        }
        switch st.st_mode & S_IFMT {
        case S_IFDIR:
          let childID = DirectoryID(st)
          result.directoryEdges[current.dirID, default: []].insert(childID)
          stack.append((nextComponents, childID))
        case S_IFLNK:
          result.symlinks.append(
            ScannedSymlink(parentID: current.dirID, components: nextComponents))
        default:
          break
        }
      }
    }
  }

  private static func listNamesForResolution(dirFD: Int32) throws -> [String] {
    do {
      return try listDirectoryNames(dirFD: dirFD)
    } catch HarnessAdapterError.ioFailure(let detail) {
      throw PathResolutionError.ioFailure(detail)
    }
  }

  private static func resolveComponentByComponent(
    _ initialComponents: [String],
    rootFD: Int32,
    rootID: DirectoryID,
    maxHops: Int,
    maxTargetBytes: Int
  ) throws -> ResolvedTarget {
    var state = ResolutionState(
      pending: Array(initialComponents.reversed()),
      dirIDStack: [rootID]
    )
    while let comp = state.pending.popLast() {
      try advanceResolution(
        comp, state: &state, rootFD: rootFD, maxHops: maxHops, maxTargetBytes: maxTargetBytes)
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
    rootFD: Int32,
    maxHops: Int,
    maxTargetBytes: Int
  ) throws {
    if isDotUTF8(comp) { return }
    if isDotDotUTF8(comp) {
      guard !state.resolved.isEmpty else {
        throw PathResolutionError.escapedRoot(viaSymlink: state.hops > 0)
      }
      state.resolved.removeLast()
      state.dirIDStack.removeLast()
      state.lastMode = S_IFDIR
      return
    }
    let probePath = (state.resolved + [comp]).joined(separator: "/")
    let parentFD = try openRelativeDirectory(rootFD: rootFD, components: state.resolved[...])
    defer { Darwin.close(parentFD) }

    var st = stat()
    guard fstatat(parentFD, comp, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw classifyStatError(errno, path: probePath, viaSymlink: state.hops > 0)
    }
    let fileType = st.st_mode & S_IFMT
    if fileType == S_IFLNK {
      state.hops += 1
      guard state.hops <= maxHops else {
        throw PathResolutionError.tooManySymlinkHops(maxHops)
      }
      let target = try readRelativeSymlinkTarget(
        parentFD: parentFD, name: comp, displayPath: probePath, maxBytes: maxTargetBytes)
      // POSIX `dir/` ≡ `dir/.`: 末尾 `/` は後続 `"."` として積み、通常ファイルへの末尾 `/` のみ拒否する。
      if target.trailingSlash { state.pending.append(".") }
      for seg in target.segments.reversed() { state.pending.append(seg) }
      return
    }
    if fileType != S_IFDIR, !state.pending.isEmpty {
      throw PathResolutionError.notADirectory(path: probePath, viaSymlink: state.hops > 0)
    }
    state.resolved.append(comp)
    if fileType == S_IFDIR { state.dirIDStack.append(DirectoryID(st)) }
    state.lastMode = st.st_mode
  }

  private static func readRelativeSymlinkTarget(
    parentFD: Int32,
    name: String,
    displayPath: String,
    maxBytes: Int
  ) throws -> (segments: [String], trailingSlash: Bool) {
    var buffer = [UInt8](repeating: 0, count: maxBytes + 2)
    let length = buffer.withUnsafeMutableBytes { raw -> Int in
      guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return -1 }
      return readlinkat(parentFD, name, base, maxBytes + 1)
    }
    if length < 0 {
      throw classifyReadlinkError(errno, path: displayPath)
    }
    guard length > 0, length <= maxBytes else {
      throw PathResolutionError.invalidSymlinkTarget(
        path: displayPath, detail: "シンボリックリンク先の長さが不正です")
    }
    guard let target = String(bytes: buffer[0..<length], encoding: .utf8) else {
      throw PathResolutionError.invalidSymlinkTarget(
        path: displayPath, detail: "シンボリックリンク先が不正 UTF-8 です")
    }
    return try parseRelativeSymlinkTarget(target, contextPath: displayPath)
  }

  private static func assertAcyclic(directoryEdges: [DirectoryID: Set<DirectoryID>]) throws {
    enum Color { case gray, black }
    struct Frame {
      let node: DirectoryID
      let neighbors: [DirectoryID]
      var nextIndex: Int
    }

    var colors: [DirectoryID: Color] = [:]
    for start in directoryEdges.keys.sorted() where colors[start] == nil {
      colors[start] = .gray
      var stack = [
        Frame(node: start, neighbors: (directoryEdges[start] ?? []).sorted(), nextIndex: 0)
      ]
      while !stack.isEmpty {
        let topIdx = stack.count - 1
        if stack[topIdx].nextIndex >= stack[topIdx].neighbors.count {
          colors[stack.removeLast().node] = .black
          continue
        }
        let neighbor = stack[topIdx].neighbors[stack[topIdx].nextIndex]
        stack[topIdx].nextIndex += 1
        switch colors[neighbor] {
        case .gray:
          throw PathResolutionError.cyclicSymlink
        case .black:
          continue
        case nil:
          colors[neighbor] = .gray
          stack.append(
            Frame(
              node: neighbor,
              neighbors: (directoryEdges[neighbor] ?? []).sorted(),
              nextIndex: 0
            ))
        }
      }
    }
  }

  private static func resolveCanonicalTarget(
    _ fullPath: String,
    displayPath: String,
    viaSymlink: Bool
  ) throws -> String {
    let result = canonicalRealPathWithErrno(fullPath)
    if let resolved = result.path { return resolved }
    let code = result.errno
    if code == ENOENT || code == ENAMETOOLONG {
      throw PathResolutionError.entryNotFound(path: displayPath, viaSymlink: viaSymlink)
    }
    if code == ENOTDIR {
      throw PathResolutionError.notADirectory(path: displayPath, viaSymlink: viaSymlink)
    }
    if code == ELOOP {
      throw PathResolutionError.cyclicSymlink
    }
    let safe = HarnessTextSanitizer.sanitizeTitle(displayPath)
    throw PathResolutionError.ioFailure(
      "実体パス \(safe) の解決に失敗しました（\(String(cString: strerror(code)))）")
  }

  private static func joinPath(root: String, relative: String) -> String {
    root.utf8.elementsEqual([0x2F]) ? "/\(relative)" : "\(root)/\(relative)"
  }
}
