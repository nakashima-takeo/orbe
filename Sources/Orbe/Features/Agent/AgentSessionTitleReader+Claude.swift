import Darwin
import Foundation

/// `claude` の JSONL パス解決・末尾チャンク段階拡大読取・純パース関数。
extension AgentSessionTitleReader {
  struct ClaudeChunkScan: Equatable {
    let sawCustom: Bool
    let lastCustom: String?
    let sawAI: Bool
    let lastAI: String?
    let lastAIOffset: Int?
    let firstCompleteLineOffset: Int
  }

  private enum ClaudePathResolution {
    case found(String)
    case missing
    case error
  }

  private static let customTitleNeedle = Data("\"custom-title\"".utf8)
  private static let aiTitleNeedle = Data("\"ai-title\"".utf8)

  /// ASCII `[A-Za-z0-9-]` 以外を `-` へ置換し、`~/.claude/projects/` 配下のディレクトリ名を作る。
  static func encodeClaudeProjectDir(_ path: String) -> String {
    String(
      path.unicodeScalars.map { scalar in
        let v = scalar.value
        let allowed =
          (v >= 0x30 && v <= 0x39)
          || (v >= 0x41 && v <= 0x5A)
          || (v >= 0x61 && v <= 0x7A)
          || v == 0x2D
        return allowed ? Character(scalar) : "-"
      })
  }

  func claudeWatchTarget(sessionId: String, cwdHints: [String]) -> String? {
    guard Self.isValidSessionId(sessionId) else { return nil }
    if let cached = claudePathCache[sessionId] { return cached }
    guard let primaryCwd = Self.expandCwdHints(cwdHints).first else { return nil }
    return roots.claudeProjectsDir
      .appendingPathComponent(Self.encodeClaudeProjectDir(primaryCwd), isDirectory: true)
      .appendingPathComponent("\(sessionId).jsonl").path
  }

  func readClaude(sessionId: String, cwdHints: [String]) -> SessionTitleLookup {
    switch resolveClaudePath(sessionId: sessionId, cwdHints: cwdHints) {
    case .missing:
      claudeFileMeta.removeValue(forKey: sessionId)
      claudeHasCustomTitle.remove(sessionId)
      return .absent
    case .error:
      claudeFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    case .found(let path):
      return readClaudeFile(at: path, sessionId: sessionId)
    }
  }

  private func readClaudeFile(at path: String, sessionId: String) -> SessionTitleLookup {
    var st = stat()
    guard stat(path, &st) == 0 else {
      if isMissingError(errno) {
        clearClaudeSessionCache(sessionId)
        return .absent
      }
      claudeFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    }
    guard isRegularFile(st), st.st_size >= 0 else {
      claudeFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    }
    let stamp = FileStamp(st)
    if let cached = claudeFileMeta[sessionId], cached.stamp == stamp {
      return cached.lookup
    }
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else {
      if isMissingError(errno) {
        clearClaudeSessionCache(sessionId)
        return .absent
      }
      claudeFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    }
    defer { close(fd) }

    var openedSt = stat()
    guard fstat(fd, &openedSt) == 0, isRegularFile(openedSt), openedSt.st_size >= 0 else {
      claudeFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    }
    let result = scanClaudeTailChunks(fd: fd, fileSize: openedSt.st_size, sessionId: sessionId)
    if result == .unavailable {
      claudeFileMeta.removeValue(forKey: sessionId)
    } else {
      claudeFileMeta[sessionId] = CachedLookup(stamp: FileStamp(openedSt), lookup: result)
    }
    return result
  }

  private func scanClaudeTailChunks(fd: Int32, fileSize: off_t, sessionId: String)
    -> SessionTitleLookup
  {
    if fileSize == 0 {
      claudeHasCustomTitle.remove(sessionId)
      return .absent
    }
    for (index, chunkSize) in Self.claudeChunkSizes.enumerated() {
      let readLength = Int(min(Int64(fileSize), Int64(chunkSize)))
      let offset = Int64(fileSize) - Int64(readLength)
      guard let data = preadExact(fd: fd, offset: off_t(offset), length: readLength) else {
        return .unavailable
      }
      let scan = Self.parseClaudeChunk(data, sessionId: sessionId, isPartialHead: offset > 0)
      let isFinalChunk = index == Self.claudeChunkSizes.count - 1
      if let decided = decideClaudeLookup(
        scan: scan, isWholeFile: offset == 0, isFinalChunk: isFinalChunk, sessionId: sessionId)
      {
        return decided
      }
    }
    return .unavailable
  }

  private func decideClaudeLookup(
    scan: ClaudeChunkScan, isWholeFile: Bool, isFinalChunk: Bool, sessionId: String
  ) -> SessionTitleLookup? {
    if isWholeFile {
      if let custom = scan.lastCustom {
        claudeHasCustomTitle.insert(sessionId)
        return .found(custom)
      }
      claudeHasCustomTitle.remove(sessionId)
      return scan.lastAI.map(SessionTitleLookup.found) ?? .absent
    }
    if scan.sawCustom {
      if let custom = scan.lastCustom {
        claudeHasCustomTitle.insert(sessionId)
        return .found(custom)
      }
      if scan.sawAI {
        claudeHasCustomTitle.remove(sessionId)
        return scan.lastAI.map(SessionTitleLookup.found) ?? .absent
      }
      guard isFinalChunk else { return nil }
      // 走査上限（1MB）まで ai-title 未観測なら解除済みとして確定し、旧手動名の残留と非キャッシュ再走査を防ぐ。
      claudeHasCustomTitle.remove(sessionId)
      return .absent
    }
    if let ai = scan.lastAI {
      if claudeHasCustomTitle.contains(sessionId) || isNearChunkHead(scan) { return nil }
      return .found(ai)
    }
    if scan.sawAI, isFinalChunk, !claudeHasCustomTitle.contains(sessionId) {
      return .absent
    }
    return nil
  }

  private func isNearChunkHead(_ scan: ClaudeChunkScan) -> Bool {
    guard let offset = scan.lastAIOffset else { return false }
    return offset - scan.firstCompleteLineOffset < Self.claudeBoundaryMargin
  }

  private func clearClaudeSessionCache(_ sessionId: String) {
    claudePathCache.removeValue(forKey: sessionId)
    claudeFileMeta.removeValue(forKey: sessionId)
    claudeHasCustomTitle.remove(sessionId)
  }

  private func resolveClaudePath(sessionId: String, cwdHints: [String]) -> ClaudePathResolution {
    if let cached = claudePathCache[sessionId] {
      if access(cached, F_OK) == 0 { return .found(cached) }
      if !isMissingError(errno) { return .error }
      claudePathCache.removeValue(forKey: sessionId)
    }
    var sawError = false
    let fileName = "\(sessionId).jsonl"
    for cwd in Self.expandCwdHints(cwdHints) {
      let dirName = Self.encodeClaudeProjectDir(cwd)
      let candidate = roots.claudeProjectsDir
        .appendingPathComponent(dirName, isDirectory: true)
        .appendingPathComponent(fileName).path
      if access(candidate, F_OK) == 0 {
        claudePathCache[sessionId] = candidate
        return .found(candidate)
      }
      if !isMissingError(errno) { sawError = true }
    }
    switch scanClaudeProjectsDir(fileName: fileName) {
    case .found(let path):
      claudePathCache[sessionId] = path
      return .found(path)
    case .error:
      return .error
    case .missing:
      return sawError ? .error : .missing
    }
  }

  private func scanClaudeProjectsDir(fileName: String) -> ClaudePathResolution {
    guard let dir = opendir(roots.claudeProjectsDir.path) else {
      return isMissingError(errno) ? .missing : .error
    }
    defer { closedir(dir) }

    var names: [String] = []
    while let entry = readdir(dir) {
      let name = withUnsafePointer(to: entry.pointee.d_name) {
        $0.withMemoryRebound(
          to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)
        ) { String(cString: $0) }
      }
      if name != ".", name != ".." { names.append(name) }
    }
    names.sort()

    var sawError = false
    for name in names {
      let candidate = roots.claudeProjectsDir
        .appendingPathComponent(name, isDirectory: true)
        .appendingPathComponent(fileName).path
      if access(candidate, F_OK) == 0 { return .found(candidate) }
      if !isMissingError(errno) { sawError = true }
    }
    return sawError ? .error : .missing
  }

  /// `claude` JSONL の末尾チャンクから `custom-title` / `ai-title` の最終値を抽出する。
  static func parseClaudeChunk(_ data: Data, sessionId: String, isPartialHead: Bool)
    -> ClaudeChunkScan
  {
    let base = data.startIndex
    let end = data.endIndex
    let start: Int
    if isPartialHead {
      guard let nl = data.firstIndex(of: 0x0A) else {
        return ClaudeChunkScan(
          sawCustom: false, lastCustom: nil, sawAI: false, lastAI: nil, lastAIOffset: nil,
          firstCompleteLineOffset: data.count)
      }
      start = nl + 1
    } else {
      start = base
    }
    let firstCompleteLineOffset = start - base
    var state = ClaudeScanState()
    var cursor = start
    while cursor < end {
      let lineEnd = data[cursor..<end].firstIndex(of: 0x0A) ?? end
      var trimmedEnd = lineEnd
      if trimmedEnd > cursor, data[trimmedEnd - 1] == 0x0D { trimmedEnd -= 1 }
      consumeClaudeLine(
        data[cursor..<trimmedEnd], relativeStart: cursor - base, sessionId: sessionId, into: &state)
      cursor = lineEnd < end ? lineEnd + 1 : end
    }
    return ClaudeChunkScan(
      sawCustom: state.sawCustom, lastCustom: state.lastCustom, sawAI: state.sawAI,
      lastAI: state.lastAI, lastAIOffset: state.lastAIOffset,
      firstCompleteLineOffset: firstCompleteLineOffset)
  }

  private struct ClaudeScanState {
    var sawCustom = false
    var lastCustom: String?
    var sawAI = false
    var lastAI: String?
    var lastAIOffset: Int?
  }

  private static func consumeClaudeLine(
    _ line: Data, relativeStart: Int, sessionId: String, into state: inout ClaudeScanState
  ) {
    guard
      line.range(of: customTitleNeedle) != nil || line.range(of: aiTitleNeedle) != nil,
      let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
    else { return }
    if let rowSessionId = obj["sessionId"] as? String, !rowSessionId.isEmpty,
      rowSessionId != sessionId
    {
      return
    }
    switch obj["type"] as? String {
    case "custom-title":
      guard let raw = obj["customTitle"] as? String else { return }
      let cleaned = TabTitle.sanitize(raw)
      state.sawCustom = true
      state.lastCustom = cleaned.isEmpty ? nil : cleaned
    case "ai-title":
      guard let raw = obj["aiTitle"] as? String else { return }
      let cleaned = TabTitle.sanitize(raw)
      state.sawAI = true
      state.lastAI = cleaned.isEmpty ? nil : cleaned
      state.lastAIOffset = cleaned.isEmpty ? nil : relativeStart
    default:
      break
    }
  }
}
