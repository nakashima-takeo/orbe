import Darwin
import Foundation

extension HarnessAdapterPathValidator {
  private struct TreeScanResult {
    var directoryEdges: [String: Set<String>] = ["": []]
    var symlinks: [[String]] = []
  }

  private struct ResolvedTarget {
    let components: [String]
    let mode: mode_t
  }

  /// `rootDir` 配下の全シンボリックリンクについて、要素単位の展開追跡（ホップ上限・絶対パス/脱出/ぶら下がり拒否）、
  /// `realpath(3)` 厳密包含、およびディレクトリ symlink を含む到達可能グラフの 3 色 DFS 閉路検査を行う。
  static func validateSymlinks(
    under rootDir: URL,
    maxHops: Int = defaultMaxSymlinkHops,
    maxTargetBytes: Int = defaultMaxSymlinkTargetBytes
  ) throws {
    let rootFD = Darwin.open(rootDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard rootFD >= 0 else {
      throw HarnessAdapterError.invalidArchive(
        "展開先ルートを開けません（\(String(cString: strerror(errno)))）")
    }
    defer { Darwin.close(rootFD) }

    guard let realRoot = canonicalRealPath(rootDir.path) else {
      throw HarnessAdapterError.invalidArchive("展開先ルートの実体パスを解決できません")
    }

    var scan = TreeScanResult()
    try scanDirectoryTree(dirFD: rootFD, relativeComponents: [], result: &scan)

    for symlinkComponents in scan.symlinks {
      try Task.checkCancellation()
      let resolved = try resolveComponentByComponent(
        symlinkComponents,
        rootFD: rootFD,
        maxHops: maxHops,
        maxTargetBytes: maxTargetBytes
      )
      guard !resolved.components.isEmpty else {
        throw HarnessAdapterError.invalidArchive("シンボリックリンクがルート自身を指しています")
      }
      let linkPath = rootDir.appendingPathComponent(symlinkComponents.joined(separator: "/")).path
      guard let realTarget = canonicalRealPath(linkPath),
        isStrictlyInside(realPath: realTarget, realRoot: realRoot)
      else {
        throw HarnessAdapterError.invalidArchive("シンボリックリンクの実体が許可境界外を指しています")
      }
      if (resolved.mode & S_IFMT) == S_IFDIR {
        let parentKey = symlinkComponents.dropLast().joined(separator: "/")
        let targetKey = resolved.components.joined(separator: "/")
        scan.directoryEdges[parentKey, default: []].insert(targetKey)
      }
    }

    try assertAcyclic(directoryEdges: scan.directoryEdges)
  }

  /// 単一の相対パスについて、要素単位の symlink 追跡と `realpath(3)` 厳密包含を検証して実体パスと `st_mode` を返す。
  static func resolveContainedRegularFile(
    components: [String],
    rootDir: URL,
    rootFD: Int32,
    maxHops: Int = defaultMaxSymlinkHops
  ) throws -> (realPath: String, mode: mode_t) {
    guard let realRoot = canonicalRealPath(rootDir.path) else {
      throw HarnessAdapterError.invalidRelativePath(components.joined(separator: "/"))
    }
    let resolved = try resolveComponentByComponent(
      components,
      rootFD: rootFD,
      maxHops: maxHops,
      maxTargetBytes: defaultMaxSymlinkTargetBytes
    )
    guard !resolved.components.isEmpty, (resolved.mode & S_IFMT) == S_IFREG else {
      throw HarnessAdapterError.invalidRelativePath(components.joined(separator: "/"))
    }
    let candidatePath = rootDir.appendingPathComponent(components.joined(separator: "/")).path
    var lst = stat()
    guard lstat(candidatePath, &lst) == 0,
      let realTarget = canonicalRealPath(candidatePath),
      isStrictlyInside(realPath: realTarget, realRoot: realRoot)
    else {
      throw HarnessAdapterError.invalidRelativePath(components.joined(separator: "/"))
    }
    var st = stat()
    guard stat(realTarget, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
      throw HarnessAdapterError.invalidRelativePath(components.joined(separator: "/"))
    }
    return (realTarget, st.st_mode)
  }

  private static func scanDirectoryTree(
    dirFD: Int32,
    relativeComponents: [String],
    result: inout TreeScanResult
  ) throws {
    try Task.checkCancellation()
    let childNames = try listDirectoryNames(dirFD: dirFD)
    let parentKey = relativeComponents.joined(separator: "/")
    result.directoryEdges[parentKey] = result.directoryEdges[parentKey] ?? []

    for name in childNames {
      var st = stat()
      guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
        throw HarnessAdapterError.invalidArchive(
          "エントリ \(name) の属性取得に失敗しました（\(String(cString: strerror(errno)))）")
      }
      let nextComponents = relativeComponents + [name]
      switch st.st_mode & S_IFMT {
      case S_IFDIR:
        let childKey = nextComponents.joined(separator: "/")
        result.directoryEdges[parentKey, default: []].insert(childKey)
        let childFD = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard childFD >= 0 else {
          throw HarnessAdapterError.invalidArchive(
            "ディレクトリ \(childKey) を開けません（\(String(cString: strerror(errno)))）")
        }
        defer { Darwin.close(childFD) }
        try scanDirectoryTree(dirFD: childFD, relativeComponents: nextComponents, result: &result)
      case S_IFLNK:
        result.symlinks.append(nextComponents)
      default:
        break
      }
    }
  }

  private struct ResolutionState {
    var pending: [String]
    var resolved: [String] = []
    var hops = 0
    var mustBeDirectory = false
    var lastMode: mode_t = S_IFDIR
  }

  private static func resolveComponentByComponent(
    _ initialComponents: [String],
    rootFD: Int32,
    maxHops: Int,
    maxTargetBytes: Int
  ) throws -> ResolvedTarget {
    var state = ResolutionState(pending: Array(initialComponents.reversed()))
    while let comp = state.pending.popLast() {
      try advanceResolution(
        comp, state: &state, rootFD: rootFD, maxHops: maxHops, maxTargetBytes: maxTargetBytes)
    }
    if state.mustBeDirectory, (state.lastMode & S_IFMT) != S_IFDIR {
      throw HarnessAdapterError.invalidArchive("ディレクトリ指定のシンボリックリンク先がディレクトリではありません")
    }
    return ResolvedTarget(components: state.resolved, mode: state.lastMode)
  }

  private static func advanceResolution(
    _ comp: String,
    state: inout ResolutionState,
    rootFD: Int32,
    maxHops: Int,
    maxTargetBytes: Int
  ) throws {
    if comp == "." { return }
    if comp == ".." {
      guard !state.resolved.isEmpty else {
        throw HarnessAdapterError.invalidArchive("シンボリックリンクが許可境界外へ脱出しています")
      }
      state.resolved.removeLast()
      state.lastMode = S_IFDIR
      return
    }
    let probePath = (state.resolved + [comp]).joined(separator: "/")
    var st = stat()
    guard fstatat(rootFD, probePath, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw HarnessAdapterError.invalidArchive("シンボリックリンク先が存在しないか参照できません: \(probePath)")
    }
    let fileType = st.st_mode & S_IFMT
    if fileType == S_IFLNK {
      state.hops += 1
      guard state.hops <= maxHops else {
        throw HarnessAdapterError.invalidArchive("シンボリックリンクの解決段数が上限（\(maxHops)）を超えました")
      }
      let target = try readRelativeSymlinkTarget(
        rootFD: rootFD, path: probePath, maxBytes: maxTargetBytes)
      if target.trailingSlash { state.mustBeDirectory = true }
      for seg in target.segments.reversed() { state.pending.append(seg) }
      return
    }
    if fileType != S_IFDIR, !state.pending.isEmpty {
      throw HarnessAdapterError.invalidArchive("非ディレクトリを経由するシンボリックリンクです: \(probePath)")
    }
    state.resolved.append(comp)
    state.lastMode = st.st_mode
  }

  private static func readRelativeSymlinkTarget(
    rootFD: Int32,
    path: String,
    maxBytes: Int
  ) throws -> (segments: [String], trailingSlash: Bool) {
    var buffer = [UInt8](repeating: 0, count: maxBytes + 2)
    let length = buffer.withUnsafeMutableBytes { raw -> Int in
      guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return -1 }
      return readlinkat(rootFD, path, base, maxBytes + 1)
    }
    guard length > 0, length <= maxBytes else {
      throw HarnessAdapterError.invalidArchive("シンボリックリンク先の長さが不正です: \(path)")
    }
    guard let target = String(bytes: buffer[0..<length], encoding: .utf8),
      !target.isEmpty,
      !target.hasPrefix("/"),
      !containsControlOrBackslash(target),
      !hasWindowsDrivePrefix(target)
    else {
      throw HarnessAdapterError.invalidArchive("不正なシンボリックリンク先です: \(path)")
    }
    let trailingSlash = target.hasSuffix("/")
    let trimmed = trailingSlash ? String(target.dropLast()) : target
    let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
    guard !parts.contains(where: \.isEmpty) else {
      throw HarnessAdapterError.invalidArchive("シンボリックリンク先に空の経路要素があります: \(path)")
    }
    return (parts.map(String.init), trailingSlash)
  }

  private static func assertAcyclic(directoryEdges: [String: Set<String>]) throws {
    enum Color { case gray, black }
    struct Frame {
      let node: String
      let neighbors: [String]
      var nextIndex: Int
    }

    var colors: [String: Color] = [:]
    for start in directoryEdges.keys.sorted() where colors[start] == nil {
      colors[start] = .gray
      var stack = [
        Frame(node: start, neighbors: (directoryEdges[start] ?? []).sorted(), nextIndex: 0)
      ]
      while !stack.isEmpty {
        let topIdx = stack.count - 1
        if stack[topIdx].nextIndex >= stack[topIdx].neighbors.count {
          let finished = stack.removeLast().node
          colors[finished] = .black
          continue
        }
        let neighbor = stack[topIdx].neighbors[stack[topIdx].nextIndex]
        stack[topIdx].nextIndex += 1
        switch colors[neighbor] {
        case .gray:
          throw HarnessAdapterError.invalidArchive("ディレクトリシンボリックリンクに循環参照があります")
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
      let name = withUnsafePointer(to: &nameBuf) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
          String(cString: $0)
        }
      }
      if name == "." || name == ".." { continue }
      names.append(name)
    }
    return names
  }
}
