import Darwin
import Foundation

/// ローカル記録からの会話名解決結果。
enum SessionTitleLookup: Equatable {
  /// 無害化済みの非空タイトルを取得できた。
  case found(String)
  /// 正常に読めたがタイトル不在・空、または対象ファイル未存在・未対応 CLI・不正 sessionId。
  case absent
  /// I/O 失敗・書込途中の構文破損・サイズ上限超過・部分走査で確定不能。既存表示名を維持する。
  case unavailable
}

/// `claude` / `codex` / `agy` がローカルに残すテキスト記録を読み取り専用で参照する。
/// インスタンス状態（`FileStamp` とパス解決キャッシュ）を持つため、単一のシリアルキュー上で使う。
final class AgentSessionTitleReader {
  /// 3 CLI のローカル記録ルート。不変の値型として main から `ioQueue` へ値コピー注入する。
  struct Roots: Equatable {
    let claudeProjectsDir: URL
    let codexSessionIndexURL: URL
    let agyAnnotationsDir: URL

    static func userDefault(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Roots {
      Roots(
        claudeProjectsDir: home.appendingPathComponent(".claude/projects", isDirectory: true),
        codexSessionIndexURL: home.appendingPathComponent(".codex/session_index.jsonl"),
        agyAnnotationsDir: home.appendingPathComponent(
          ".gemini/antigravity-cli/annotations", isDirectory: true))
    }
  }

  /// テスト隔離用の差し替え口（main スレッド専用。`ioQueue` からは直接参照しない）。
  static var rootsOverride: Roots?

  static func currentRoots() -> Roots {
    rootsOverride ?? Roots.userDefault()
  }

  static let supportedCommands: Set<String> = ["claude", "codex", "agy"]
  static let claudeChunkSizes = [64 * 1024, 256 * 1024, 1024 * 1024]
  static let claudeBoundaryMargin = 4096
  static let maxCodexIndexBytes = 16 * 1024 * 1024
  static let maxAgyAnnotationBytes = 64 * 1024

  struct FileStamp: Equatable {
    let dev: dev_t
    let ino: ino_t
    let size: off_t
    let mtimeSec: Int
    let mtimeNsec: Int

    init(_ st: stat) {
      dev = st.st_dev
      ino = st.st_ino
      size = st.st_size
      mtimeSec = st.st_mtimespec.tv_sec
      mtimeNsec = st.st_mtimespec.tv_nsec
    }
  }

  struct CachedLookup {
    let stamp: FileStamp
    let lookup: SessionTitleLookup
  }

  private struct CodexCache {
    let stamp: FileStamp
    let titles: [String: String]
  }

  private enum FileReadResult {
    case loaded(FileStamp, Data)
    case missing
    case unavailable
  }

  let roots: Roots

  var claudePathCache: [String: String] = [:]
  var claudeFileMeta: [String: CachedLookup] = [:]
  var claudeHasCustomTitle: Set<String> = []
  private var codexCache: CodexCache?
  private var agyFileMeta: [String: CachedLookup] = [:]

  init(roots: Roots) {
    self.roots = roots
  }

  static func isSupported(command: String) -> Bool {
    supportedCommands.contains(command)
  }

  static func isValidSessionId(_ sessionId: String) -> Bool {
    AgentCatalog.isSafeSessionId(sessionId) && sessionId != "." && sessionId != ".."
  }

  /// 各候補パスについて `[realpath(p), p]` の順で重複を除いて並べる。
  static func expandCwdHints(_ rawPaths: [String]) -> [String] {
    var result: [String] = []
    var seen: Set<String> = []
    for raw in rawPaths where !raw.isEmpty {
      if let resolved = resolveRealPath(raw), seen.insert(resolved).inserted {
        result.append(resolved)
      }
      if seen.insert(raw).inserted {
        result.append(raw)
      }
    }
    return result
  }

  private static func resolveRealPath(_ path: String) -> String? {
    guard let ptr = realpath(path, nil) else { return nil }
    defer { free(ptr) }
    return String(cString: ptr)
  }

  func lookup(command: String, sessionId: String, cwdHints: [String] = []) -> SessionTitleLookup {
    guard Self.isValidSessionId(sessionId) else { return .absent }
    switch command {
    case "claude": return readClaude(sessionId: sessionId, cwdHints: cwdHints)
    case "codex": return readCodex(sessionId: sessionId)
    case "agy": return readAgy(sessionId: sessionId)
    default: return .absent
    }
  }

  func agyWatchTarget(sessionId: String) -> String? {
    guard Self.isValidSessionId(sessionId) else { return nil }
    return roots.agyAnnotationsDir.appendingPathComponent("\(sessionId).pbtxt").path
  }

  /// 追跡対象から外れた `claude` / `agy` のセッション単位キャッシュを整理する。
  func prune(activeClaudeIds: Set<String>, activeAgyIds: Set<String>) {
    claudePathCache = claudePathCache.filter { activeClaudeIds.contains($0.key) }
    claudeFileMeta = claudeFileMeta.filter { activeClaudeIds.contains($0.key) }
    claudeHasCustomTitle.formIntersection(activeClaudeIds)
    agyFileMeta = agyFileMeta.filter { activeAgyIds.contains($0.key) }
  }

  // MARK: - codex / agy

  private func readCodex(sessionId: String) -> SessionTitleLookup {
    let path = roots.codexSessionIndexURL.path
    var st = stat()
    guard stat(path, &st) == 0 else {
      if isMissingError(errno) {
        codexCache = nil
        return .absent
      }
      return .unavailable
    }
    guard isRegularFile(st), st.st_size >= 0, st.st_size <= off_t(Self.maxCodexIndexBytes) else {
      codexCache = nil
      return .unavailable
    }
    let stamp = FileStamp(st)
    if let cached = codexCache, cached.stamp == stamp {
      return cached.titles[sessionId].map(SessionTitleLookup.found) ?? .absent
    }
    switch readBoundedFile(at: path, maxBytes: Self.maxCodexIndexBytes) {
    case .missing:
      codexCache = nil
      return .absent
    case .unavailable:
      codexCache = nil
      return .unavailable
    case .loaded(let openedStamp, let data):
      let titles = Self.parseCodexIndex(data)
      codexCache = CodexCache(stamp: openedStamp, titles: titles)
      return titles[sessionId].map(SessionTitleLookup.found) ?? .absent
    }
  }

  private func readAgy(sessionId: String) -> SessionTitleLookup {
    let path = roots.agyAnnotationsDir.appendingPathComponent("\(sessionId).pbtxt").path
    var st = stat()
    guard stat(path, &st) == 0 else {
      let err = errno
      agyFileMeta.removeValue(forKey: sessionId)
      return isMissingError(err) ? .absent : .unavailable
    }
    guard isRegularFile(st), st.st_size >= 0, st.st_size <= off_t(Self.maxAgyAnnotationBytes) else {
      agyFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    }
    let stamp = FileStamp(st)
    if let cached = agyFileMeta[sessionId], cached.stamp == stamp {
      return cached.lookup
    }
    switch readBoundedFile(at: path, maxBytes: Self.maxAgyAnnotationBytes) {
    case .missing:
      agyFileMeta.removeValue(forKey: sessionId)
      return .absent
    case .unavailable:
      agyFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    case .loaded(let openedStamp, let data):
      let result = Self.parseAgyAnnotation(data)
      if result == .unavailable {
        agyFileMeta.removeValue(forKey: sessionId)
      } else {
        agyFileMeta[sessionId] = CachedLookup(stamp: openedStamp, lookup: result)
      }
      return result
    }
  }

  /// `codex` の `session_index.jsonl` から `id -> 最終 thread_name` 索引を組む。
  static func parseCodexIndex(_ data: Data) -> [String: String] {
    var titles: [String: String] = [:]
    var cursor = data.startIndex
    let end = data.endIndex
    while cursor < end {
      let lineEnd = data[cursor..<end].firstIndex(of: 0x0A) ?? end
      var trimmedEnd = lineEnd
      if trimmedEnd > cursor, data[trimmedEnd - 1] == 0x0D { trimmedEnd -= 1 }
      let line = data[cursor..<trimmedEnd]
      cursor = lineEnd < end ? lineEnd + 1 : end
      guard !line.isEmpty,
        let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
        let id = obj["id"] as? String, !id.isEmpty,
        let rawName = obj["thread_name"] as? String
      else { continue }
      let cleaned = TabTitle.sanitize(rawName)
      if cleaned.isEmpty {
        titles.removeValue(forKey: id)
      } else {
        titles[id] = cleaned
      }
    }
    return titles
  }

  // MARK: - POSIX I/O

  private func readBoundedFile(at path: String, maxBytes: Int) -> FileReadResult {
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return isMissingError(errno) ? .missing : .unavailable }
    defer { close(fd) }

    var st = stat()
    guard fstat(fd, &st) == 0, isRegularFile(st), st.st_size >= 0, st.st_size <= off_t(maxBytes)
    else { return .unavailable }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(Int(st.st_size))
    var buffer = [UInt8](repeating: 0, count: min(max(Int(st.st_size), 4096), 64 * 1024))
    while true {
      let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
      if n > 0 {
        if bytes.count + n > maxBytes { return .unavailable }
        bytes.append(contentsOf: buffer[0..<n])
      } else if n == 0 {
        return .loaded(FileStamp(st), Data(bytes))
      } else if errno != EINTR {
        return .unavailable
      }
    }
  }

  func preadExact(fd: Int32, offset: off_t, length: Int) -> Data? {
    var buffer = [UInt8](repeating: 0, count: length)
    var total = 0
    while total < length {
      let n = buffer.withUnsafeMutableBytes {
        Darwin.pread(fd, $0.baseAddress?.advanced(by: total), length - total, offset + off_t(total))
      }
      if n > 0 {
        total += n
      } else if n == 0 {
        // 読取中にファイルが縮小した場合は整合しないため未確定として再読込へ委ねる。
        return nil
      } else if errno != EINTR {
        return nil
      }
    }
    return Data(buffer)
  }

  func isRegularFile(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFREG }
  func isMissingError(_ code: Int32) -> Bool { code == ENOENT || code == ENOTDIR }
}
