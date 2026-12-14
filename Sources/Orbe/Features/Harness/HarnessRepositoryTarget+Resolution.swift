import Darwin
import Foundation

/// 検証済み git `commonDir` の正準絶対パス。
/// SQLite `BINARY` 主キー照合と一致させるため、等価性とハッシュを生 UTF-8 バイト列で定義する。
struct HarnessGitCommonDir: Equatable, Hashable, Sendable {
  let path: String

  init?(_ path: String) {
    guard HarnessRepositoryScope.isCanonicalScopePath(path) else { return nil }
    self.path = path
  }

  init?(scope: HarnessRepositoryScope) {
    guard scope.kind == .git else { return nil }
    self.init(scope.path)
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.path.utf8.elementsEqual(rhs.path.utf8)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(path.utf8.count)
    for byte in path.utf8 {
      hasher.combine(byte)
    }
  }
}

extension HarnessRepositoryTarget {
  private static let dotGitBytes: [UInt8] = Array(".git".utf8)

  /// タブ `cwd` が `nil` または空文字のときのみ `workspaceRootPath` を返す。
  static func effectivePath(tabCwd: String?, workspaceRootPath: String) -> String {
    if let tabCwd, !tabCwd.isEmpty {
      return tabCwd
    }
    return workspaceRootPath
  }

  static func resolve(tabCwd: String?, workspaceRootPath: String) -> HarnessRepositoryTarget? {
    resolve(path: effectivePath(tabCwd: tabCwd, workspaceRootPath: workspaceRootPath))
  }

  static func expandPathResolvingSymlinks(_ path: String) -> String? {
    POSIXPathExpander.expand(path)
  }

  var gitCommonDir: HarnessGitCommonDir? {
    HarnessGitCommonDir(scope: scope)
  }

  var displayName: String {
    let sourcePath = scope.kind == .git ? scope.path : worktreeRoot
    let components = sourcePath.utf8.split(
      separator: UInt8(ascii: "/"),
      omittingEmptySubsequences: true
    )
    guard let last = components.last else { return "/" }
    if scope.kind == .git,
      last.elementsEqual(Self.dotGitBytes),
      components.count >= 2
    {
      return String(validating: components[components.count - 2], as: UTF8.self) ?? "/"
    }
    return String(validating: last, as: UTF8.self) ?? "/"
  }
}

private enum POSIXPathExpander {
  private static let maxSymlinkHops = 40

  private struct State {
    var resolved: [[UInt8]] = []
    var pending: [[UInt8]] = []
    var hasMissingPrefix = false
    var currentIsNonDirectory = false
    var hops = 0
  }

  /// `/` から左→右へ成分単位に `lstat`＋`readlink` 展開する。
  /// 循環・ホップ上限超過・`readlink` 失敗・`ENOENT` 以外の `lstat` エラー・不正 UTF-8/NUL・
  /// 不在セグメント配下の `..`・非ディレクトリ配下の遷移はすべて fail-closed `nil` を返す。
  static func expand(_ path: String) -> String? {
    let rawBytes = Array(path.utf8)
    guard rawBytes.first == 0x2F, !rawBytes.contains(0x00) else { return nil }
    var state = State()
    var trailingSlash = rawBytes.count > 1 && rawBytes.last == 0x2F
    pushComponents(rawBytes, into: &state.pending)

    while let component = state.pending.popLast() {
      guard step(component, state: &state, trailingSlash: &trailingSlash) else { return nil }
    }
    if trailingSlash, state.currentIsNonDirectory { return nil }
    return joinPath(state.resolved)
  }

  private static func step(
    _ component: [UInt8],
    state: inout State,
    trailingSlash: inout Bool
  ) -> Bool {
    if component.elementsEqual([0x2E]) {
      return !state.currentIsNonDirectory
    }
    if component.elementsEqual([0x2E, 0x2E]) {
      guard !state.hasMissingPrefix, !state.currentIsNonDirectory else { return false }
      if !state.resolved.isEmpty { state.resolved.removeLast() }
      return true
    }
    if state.hasMissingPrefix {
      state.resolved.append(component)
      return true
    }
    guard !state.currentIsNonDirectory,
      let candidate = joinPath(state.resolved, appending: component)
    else { return false }
    return probeComponent(component, at: candidate, state: &state, trailingSlash: &trailingSlash)
  }

  private static func probeComponent(
    _ component: [UInt8],
    at candidate: String,
    state: inout State,
    trailingSlash: inout Bool
  ) -> Bool {
    var st = stat()
    if lstat(candidate, &st) != 0 {
      guard errno == ENOENT else { return false }
      state.hasMissingPrefix = true
      state.resolved.append(component)
      return true
    }
    switch st.st_mode & S_IFMT {
    case S_IFLNK:
      return expandSymlink(at: candidate, state: &state, trailingSlash: &trailingSlash)
    case S_IFDIR:
      state.resolved.append(component)
      state.currentIsNonDirectory = false
      return true
    default:
      state.resolved.append(component)
      state.currentIsNonDirectory = true
      return true
    }
  }

  private static func expandSymlink(
    at candidate: String,
    state: inout State,
    trailingSlash: inout Bool
  ) -> Bool {
    guard state.hops < maxSymlinkHops, let targetBytes = readSymlinkTarget(atPath: candidate) else {
      return false
    }
    state.hops += 1
    if targetBytes.first == 0x2F {
      state.resolved.removeAll(keepingCapacity: true)
      state.currentIsNonDirectory = false
    }
    if state.pending.isEmpty, targetBytes.count > 1, targetBytes.last == 0x2F {
      trailingSlash = true
    }
    pushComponents(targetBytes, into: &state.pending)
    return true
  }

  private static func pushComponents(_ bytes: [UInt8], into pending: inout [[UInt8]]) {
    let parts = bytes.split(separator: 0x2F, omittingEmptySubsequences: true)
    for part in parts.reversed() {
      pending.append(Array(part))
    }
  }

  private static func readSymlinkTarget(atPath path: String) -> [UInt8]? {
    var capacity = Int(MAXPATHLEN) + 1
    let maxCapacity = Int(MAXPATHLEN) * 4
    while capacity <= maxCapacity {
      var buffer = [UInt8](repeating: 0, count: capacity)
      let length = buffer.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return readlink(path, base.assumingMemoryBound(to: CChar.self), raw.count)
      }
      guard length > 0 else { return nil }
      if length < capacity {
        let bytes = Array(buffer[..<length])
        guard !bytes.contains(0x00), String(validating: bytes, as: UTF8.self) != nil else {
          return nil
        }
        return bytes
      }
      capacity *= 2
    }
    return nil
  }

  private static func joinPath(_ components: [[UInt8]], appending extra: [UInt8]? = nil) -> String?
  {
    if components.isEmpty, extra == nil { return "/" }
    var bytes: [UInt8] = []
    for part in components {
      bytes.append(0x2F)
      bytes.append(contentsOf: part)
    }
    if let extra {
      bytes.append(0x2F)
      bytes.append(contentsOf: extra)
    }
    return String(validating: bytes, as: UTF8.self)
  }
}
