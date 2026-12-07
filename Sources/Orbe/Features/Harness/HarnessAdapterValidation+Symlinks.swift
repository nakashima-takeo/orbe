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

  /// `rootDir` 配下の全シンボリックリンクについて、要素単位の展開追跡（ホップ上限・総ステップ上限・
  /// 絶対パス/脱出/ぶら下がり拒否）、`realpath(3)` 厳密包含（`ENAMETOOLONG` 時は FD 再検証）、
  /// および `(st_dev, st_ino)` ベースの 3 色 DFS 閉路検査を行う。
  static func validateSymlinks(
    under rootDir: URL,
    maxHops: Int = defaultMaxSymlinkHops,
    maxTargetBytes: Int = defaultMaxSymlinkTargetBytes,
    maxTotalResolutionSteps: Int = defaultMaxTotalResolutionSteps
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

    let limits = ResolutionLimits(
      maxHops: maxHops, maxTargetBytes: maxTargetBytes, maxTotalSteps: maxTotalResolutionSteps)
    var remainingSteps = maxTotalResolutionSteps
    for symlink in scan.symlinks {
      try Task.checkCancellation()
      let resolved = try resolveComponentByComponent(
        symlink.components,
        rootFD: rootFD,
        rootID: rootID,
        limits: limits,
        remainingSteps: &remainingSteps
      )
      guard !resolved.components.isEmpty else {
        throw PathResolutionError.pointsToRoot
      }
      let relPath = symlink.components.joined(separator: "/")
      let linkPath = joinPath(root: realRoot, relative: relPath)
      do {
        let realTarget = try resolveCanonicalTarget(
          linkPath, displayPath: relPath, viaSymlink: true)
        guard isStrictlyInside(realPath: realTarget, realRoot: realRoot) else {
          throw PathResolutionError.outsideBoundary(path: relPath, viaSymlink: true)
        }
      } catch PathResolutionError.pathTooLong {
        try verifyResolvedTargetByFD(
          rootFD: rootFD, resolvedComponents: resolved.components, displayPath: relPath)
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
    let limits = ResolutionLimits(
      maxHops: maxHops,
      maxTargetBytes: defaultMaxSymlinkTargetBytes,
      maxTotalSteps: defaultMaxTotalResolutionSteps
    )
    var remainingSteps = defaultMaxTotalResolutionSteps
    let resolved = try resolveComponentByComponent(
      components,
      rootFD: rootFD,
      rootID: DirectoryID(rootStat),
      limits: limits,
      remainingSteps: &remainingSteps,
      checkCancellation: false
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

    guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name) else {
      throw HarnessAdapterError.ioFailure("ディレクトリエントリのレイアウト取得に失敗しました")
    }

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
      let bounded = max(
        0, min(Int(entry.pointee.d_namlen), Int(entry.pointee.d_reclen) - nameOffset))
      let raw = UnsafeRawBufferPointer(
        start: UnsafeRawPointer(entry).advanced(by: nameOffset), count: bounded)
      let length = raw.firstIndex(of: 0) ?? bounded
      // swiftlint:disable:next optional_data_string_conversion
      let name = String(decoding: raw[0..<length], as: UTF8.self)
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
          let code = errno
          throw classifyStatError(
            code, path: nextComponents.joined(separator: "/"), viaSymlink: false)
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

  private static func verifyResolvedTargetByFD(
    rootFD: Int32,
    resolvedComponents: [String],
    displayPath: String
  ) throws {
    guard let leaf = resolvedComponents.last else {
      throw PathResolutionError.pointsToRoot
    }
    let parentFD = try openRelativeDirectory(
      rootFD: rootFD, components: resolvedComponents.dropLast())
    defer { Darwin.close(parentFD) }

    var st = stat()
    guard fstatat(parentFD, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw classifyStatError(errno, path: displayPath, viaSymlink: true)
    }
    guard (st.st_mode & S_IFMT) != S_IFLNK else {
      throw PathResolutionError.outsideBoundary(path: displayPath, viaSymlink: true)
    }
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
    if code == ENOENT {
      throw PathResolutionError.entryNotFound(path: displayPath, viaSymlink: viaSymlink)
    }
    if code == ENAMETOOLONG {
      throw PathResolutionError.pathTooLong(path: displayPath, viaSymlink: viaSymlink)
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
