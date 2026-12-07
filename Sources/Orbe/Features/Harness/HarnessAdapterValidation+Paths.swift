import Darwin
import Foundation

extension HarnessAdapterPathValidator {
  /// `(st_dev, st_ino)` によるカーネル同一性キー（case-insensitive APFS の表記差を吸収する）。
  struct DirectoryID: Hashable, Comparable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ st: stat) {
      self.device = st.st_dev
      self.inode = st.st_ino
    }

    static func < (lhs: DirectoryID, rhs: DirectoryID) -> Bool {
      if lhs.device != rhs.device { return lhs.device < rhs.device }
      return lhs.inode < rhs.inode
    }
  }

  /// パス・シンボリックリンク検証の文脈非依存エラー。各呼出境界で 1 回だけ `HarnessAdapterError` へ変換する。
  enum PathResolutionError: Error, Equatable, Sendable {
    case entryNotFound(path: String, viaSymlink: Bool)
    case pathTooLong(path: String, viaSymlink: Bool)
    case notADirectory(path: String, viaSymlink: Bool)
    case notARegularFile(path: String)
    case invalidFileSize(label: String)
    case escapedRoot(viaSymlink: Bool)
    case pointsToRoot
    case outsideBoundary(path: String, viaSymlink: Bool)
    case tooManySymlinkHops(Int)
    case resolutionLimitExceeded(Int)
    case invalidSymlinkTarget(path: String, detail: String)
    case cyclicSymlink
    case invalidDirectory(path: String, detail: String)
    case ioFailure(String)

    var reason: String {
      switch self {
      case .entryNotFound(let path, let viaSymlink):
        let safe = HarnessTextSanitizer.sanitizeTitle(path)
        if viaSymlink {
          return safe.isEmpty ? "シンボリックリンク先が存在しません" : "シンボリックリンク先が存在しません: \(safe)"
        }
        return safe.isEmpty ? "対象パスが存在しません" : "対象パスが存在しません: \(safe)"
      case .pathTooLong(let path, let viaSymlink):
        let safe = HarnessTextSanitizer.sanitizeTitle(path)
        if viaSymlink {
          return safe.isEmpty
            ? "シンボリックリンクのパス長が上限を超えています"
            : "シンボリックリンクのパス長が上限を超えています: \(safe)"
        }
        return safe.isEmpty ? "パス長が上限を超えています" : "パス長が上限を超えています: \(safe)"
      case .notADirectory(let path, let viaSymlink):
        let safe = HarnessTextSanitizer.sanitizeTitle(path)
        return viaSymlink
          ? "非ディレクトリを経由するシンボリックリンクです: \(safe)"
          : "経路途中に非ディレクトリが含まれています: \(safe)"
      case .notARegularFile(let path):
        return "対象が通常ファイルではありません: \(HarnessTextSanitizer.sanitizeTitle(path))"
      case .invalidFileSize(let label):
        return "\(label) の種別またはサイズが不正です"
      case .escapedRoot(let viaSymlink):
        return viaSymlink
          ? "シンボリックリンクが許可境界外へ脱出しています"
          : "パスが許可境界外へ脱出しています"
      case .pointsToRoot:
        return "シンボリックリンクがルート自身を指しています"
      case .outsideBoundary(let path, let viaSymlink):
        let safe = HarnessTextSanitizer.sanitizeTitle(path)
        if viaSymlink {
          return safe.isEmpty
            ? "シンボリックリンクの実体が許可境界外を指しています"
            : "シンボリックリンクの実体が許可境界外を指しています: \(safe)"
        }
        return safe.isEmpty ? "実体パスが許可境界外を指しています" : "実体パスが許可境界外を指しています: \(safe)"
      case .tooManySymlinkHops(let limit):
        return "シンボリックリンクの解決段数が上限（\(limit)）を超えました"
      case .resolutionLimitExceeded(let limit):
        return "シンボリックリンクの総解決ステップ数が上限（\(limit)）を超えました"
      case .invalidSymlinkTarget(let path, let detail):
        let safe = HarnessTextSanitizer.sanitizeTitle(path)
        return safe.isEmpty ? detail : "\(detail): \(safe)"
      case .cyclicSymlink:
        return "ディレクトリシンボリックリンクに循環参照があります"
      case .invalidDirectory(let path, let detail):
        let safe = HarnessTextSanitizer.sanitizeTitle(path)
        return safe.isEmpty ? detail : "\(detail): \(safe)"
      case .ioFailure(let detail):
        return detail
      }
    }

    func mapToAdapterError(_ mapNonIO: (String) -> HarnessAdapterError) -> HarnessAdapterError {
      if case .ioFailure(let detail) = self { return .ioFailure(detail) }
      return mapNonIO(reason)
    }
  }

  static func hasLeadingSlash(_ raw: String) -> Bool {
    raw.utf8.first == 0x2F
  }

  static func hasTrailingSlash(_ raw: String) -> Bool {
    raw.utf8.last == 0x2F
  }

  static func dropTrailingSlashUTF8(_ raw: String) -> String {
    guard hasTrailingSlash(raw) else { return raw }
    return String(validating: raw.utf8.dropLast(), as: UTF8.self) ?? raw
  }

  static func splitSlashUTF8(_ raw: String) -> [String] {
    raw.utf8.split(separator: 0x2F, omittingEmptySubsequences: false).map {
      String(validating: $0, as: UTF8.self) ?? ""
    }
  }

  static func isDotUTF8(_ value: String) -> Bool {
    value.utf8.elementsEqual([0x2E])
  }

  static func isDotDotUTF8(_ value: String) -> Bool {
    value.utf8.elementsEqual([0x2E, 0x2E])
  }

  static func isStrictlyInside(realPath: String, realRoot: String) -> Bool {
    let pathBytes = realPath.utf8
    let rootBytes = realRoot.utf8
    guard !pathBytes.isEmpty, !rootBytes.isEmpty, !pathBytes.elementsEqual(rootBytes) else {
      return false
    }
    if rootBytes.elementsEqual([0x2F]) {
      return pathBytes.first == 0x2F
    }
    guard pathBytes.count > rootBytes.count + 1, pathBytes.starts(with: rootBytes) else {
      return false
    }
    let boundaryIndex = pathBytes.index(pathBytes.startIndex, offsetBy: rootBytes.count)
    return pathBytes[boundaryIndex] == 0x2F
  }

  static func parseRelativeSymlinkTarget(
    _ target: String,
    contextPath: String = ""
  ) throws -> (segments: [String], trailingSlash: Bool) {
    guard !target.isEmpty,
      !hasLeadingSlash(target),
      !containsControlOrBackslash(target),
      !hasWindowsDrivePrefix(target)
    else {
      throw PathResolutionError.invalidSymlinkTarget(
        path: contextPath, detail: "不正なシンボリックリンク先です")
    }
    let trailingSlash = hasTrailingSlash(target)
    let trimmed = trailingSlash ? dropTrailingSlashUTF8(target) : target
    let parts = splitSlashUTF8(trimmed)
    guard !parts.contains(where: \.isEmpty) else {
      throw PathResolutionError.invalidSymlinkTarget(
        path: contextPath, detail: "シンボリックリンク先に空の経路要素があります")
    }
    return (parts, trailingSlash)
  }

  static func validateLexicalSymlinkContainment(
    target: String,
    parentComponents: ArraySlice<String>,
    contextPath: String = ""
  ) throws {
    let parsed = try parseRelativeSymlinkTarget(target, contextPath: contextPath)
    var stack = Array(parentComponents)
    for part in parsed.segments {
      if isDotUTF8(part) { continue }
      if isDotDotUTF8(part) {
        guard !stack.isEmpty else {
          throw PathResolutionError.escapedRoot(viaSymlink: true)
        }
        stack.removeLast()
        continue
      }
      stack.append(part)
    }
    guard !stack.isEmpty else {
      throw PathResolutionError.pointsToRoot
    }
  }

  static func canonicalPath(ofFD fd: Int32) -> String? {
    var buf = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
    let rc = buf.withUnsafeMutableBytes { raw -> Int32 in
      guard let base = raw.baseAddress else { return -1 }
      return fcntl(fd, F_GETPATH, base)
    }
    guard rc == 0 else { return nil }
    let end = buf.firstIndex(of: 0) ?? buf.count
    guard end > 0 else { return nil }
    return String(validating: buf[0..<end], as: UTF8.self)
  }

  static func canonicalRealPathWithErrno(_ path: String) -> (path: String?, errno: Int32) {
    errno = 0
    guard let resolved = Darwin.realpath(path, nil) else { return (nil, errno) }
    defer { free(resolved) }
    return (String(cString: resolved), 0)
  }

  /// 1 要素ずつ `openat(..., O_DIRECTORY | O_NOFOLLOW)` をリレーし、同時保持 FD 最大 2 本で開く。
  static func openRelativeDirectory(
    rootFD: Int32,
    components: ArraySlice<String>,
    recoverPermission: Bool = false
  ) throws -> Int32 {
    var currentFD = dup(rootFD)
    guard currentFD >= 0 else {
      throw PathResolutionError.ioFailure(
        "ディレクトリ記述子の複製に失敗しました（\(String(cString: strerror(errno)))）")
    }
    var walked: [String] = []
    for comp in components {
      walked.append(comp)
      var nextFD = openat(currentFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
      if nextFD < 0, recoverPermission, errno == EACCES {
        _ = fchmodat(currentFD, comp, 0o700, AT_SYMLINK_NOFOLLOW)
        nextFD = openat(currentFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
      }
      let openErr = errno
      Darwin.close(currentFD)
      guard nextFD >= 0 else {
        throw classifyDirectoryOpenError(openErr, path: walked.joined(separator: "/"))
      }
      currentFD = nextFD
    }
    return currentFD
  }

  /// `O_RDONLY | O_NOFOLLOW | O_NONBLOCK` で開いた FD の通常ファイル検証とサイズ上限付き読込。
  static func readRegularFileFD(fd: Int32, maxBytes: Int, label: String) throws -> Data {
    var st = stat()
    guard fstat(fd, &st) == 0 else {
      throw PathResolutionError.ioFailure(
        "\(label) の属性取得に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0, st.st_size <= maxBytes else {
      throw PathResolutionError.invalidFileSize(label: label)
    }
    var data = Data()
    data.reserveCapacity(Int(st.st_size))
    var buf = [UInt8](repeating: 0, count: 16 * 1024)
    while true {
      let n = Darwin.read(fd, &buf, buf.count)
      if n > 0 {
        guard data.count + n <= maxBytes else {
          throw PathResolutionError.invalidFileSize(label: label)
        }
        data.append(contentsOf: buf[0..<n])
        continue
      }
      if n == 0 { break }
      if errno == EINTR { continue }
      throw PathResolutionError.ioFailure(
        "\(label) の読込に失敗しました（\(String(cString: strerror(errno)))）")
    }
    return data
  }

  static func hasNPXEntryPrefix(components: [String], packageName: String) -> Bool {
    let prefix = ["node_modules"] + splitSlashUTF8(packageName)
    guard components.count > prefix.count else { return false }
    return zip(prefix, components).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
  }

  /// `node_modules` および `@scope` / `<name>` を `O_NOFOLLOW` で開き、`realNodeModules` 厳密包含を検証する。
  static func verifyNPXPackageDirectory(
    payloadFD: Int32,
    realPayload: String,
    packageName: String
  ) throws -> String {
    let nmFD = openat(payloadFD, "node_modules", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard nmFD >= 0 else {
      throw classifyDirectoryOpenError(errno, path: "node_modules")
    }
    defer { Darwin.close(nmFD) }

    guard let realNodeModules = canonicalPath(ofFD: nmFD) else {
      throw PathResolutionError.ioFailure("node_modules の実体パスを解決できません")
    }
    guard isStrictlyInside(realPath: realNodeModules, realRoot: realPayload) else {
      throw PathResolutionError.outsideBoundary(path: "node_modules", viaSymlink: false)
    }

    let pkgSegments = splitSlashUTF8(packageName)
    let pkgFD = try openRelativeDirectory(rootFD: nmFD, components: pkgSegments[...])
    defer { Darwin.close(pkgFD) }

    guard let realPackageDir = canonicalPath(ofFD: pkgFD) else {
      throw PathResolutionError.ioFailure("パッケージディレクトリの実体パスを解決できません")
    }
    guard isStrictlyInside(realPath: realPackageDir, realRoot: realNodeModules) else {
      throw PathResolutionError.outsideBoundary(
        path: "node_modules/\(packageName)", viaSymlink: false)
    }
    return realPackageDir
  }

  static func classifyDirectoryOpenError(_ code: Int32, path: String) -> PathResolutionError {
    if code == ENOENT {
      return .entryNotFound(path: path, viaSymlink: false)
    }
    if code == ENAMETOOLONG {
      return .pathTooLong(path: path, viaSymlink: false)
    }
    if code == ELOOP || code == ENOTDIR {
      return .notADirectory(path: path, viaSymlink: false)
    }
    let safe = HarnessTextSanitizer.sanitizeTitle(path)
    return .ioFailure("ディレクトリ \(safe) を開けません（\(String(cString: strerror(code)))）")
  }

  static func classifyStatError(
    _ code: Int32,
    path: String,
    viaSymlink: Bool
  ) -> PathResolutionError {
    if code == ENOENT {
      return .entryNotFound(path: path, viaSymlink: viaSymlink)
    }
    if code == ENAMETOOLONG {
      return .pathTooLong(path: path, viaSymlink: viaSymlink)
    }
    if code == ENOTDIR {
      return .notADirectory(path: path, viaSymlink: viaSymlink)
    }
    let safe = HarnessTextSanitizer.sanitizeTitle(path)
    return .ioFailure("エントリ \(safe) の属性取得に失敗しました（\(String(cString: strerror(code)))）")
  }

  static func classifyReadlinkError(_ code: Int32, path: String) -> PathResolutionError {
    if code == ENOENT {
      return .entryNotFound(path: path, viaSymlink: true)
    }
    if code == ENAMETOOLONG {
      return .pathTooLong(path: path, viaSymlink: true)
    }
    if code == ENOTDIR || code == EINVAL {
      return .invalidSymlinkTarget(path: path, detail: "シンボリックリンク先を読み取れません")
    }
    let safe = HarnessTextSanitizer.sanitizeTitle(path)
    return .ioFailure(
      "シンボリックリンク \(safe) の読取に失敗しました（\(String(cString: strerror(code)))）")
  }

  static func classifyRootOpenError(_ code: Int32) -> PathResolutionError {
    if code == ENOENT {
      return .entryNotFound(path: "", viaSymlink: false)
    }
    if code == ENAMETOOLONG {
      return .pathTooLong(path: "", viaSymlink: false)
    }
    if code == ELOOP || code == ENOTDIR {
      return .invalidDirectory(path: "", detail: "展開先ルートが実ディレクトリではありません")
    }
    return .ioFailure("展開先ルートを開けません（\(String(cString: strerror(code)))）")
  }
}
