import Darwin
import Foundation
import OrbeSessionLog

extension AgentSessionTitleReader {
  private struct ClaudeChunkScan {
    var sawCustom = false
    var lastCustom: String?
    var sawAI = false
    var lastAI: String?
    var lastAIOffset: Int?
    var hasUnreadableLine = false
    let firstCompleteLineOffset: Int

    var absence: AgentRecordLookup<String> { hasUnreadableLine ? .unavailable : .absent }
  }

  // JSONSerialization は、入れ子の深い行で DispatchQueue のスレッドのスタックを使い切る。
  private struct ClaudeTitleRow: Decodable {
    let type: String
    let sessionId: String?
    let customTitle: String?
    let aiTitle: String?
  }

  private static let customTitleNeedle = Data("\"custom-title\"".utf8)
  private static let aiTitleNeedle = Data("\"ai-title\"".utf8)
  private static let titleMarker = Array("-title\"".utf8)

  func readClaude(sessionId: String, cwdHints: [String]) -> AgentRecordLookup<String> {
    switch claudeLocator.locate(sessionId: sessionId, cwdHints: cwdHints) {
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

  private func readClaudeFile(at path: String, sessionId: String) -> AgentRecordLookup<String> {
    let stamp: AgentRecordFile.Stamp
    switch AgentRecordFile.status(at: path) {
    case .file(let current): stamp = current
    case .missing:
      clearClaudeSessionCache(sessionId)
      return .absent
    case .unavailable:
      claudeFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    }
    if let cached = claudeFileMeta[sessionId], cached.stamp == stamp {
      return cached.lookup
    }
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else {
      if AgentRecordFile.isMissing(errno) {
        clearClaudeSessionCache(sessionId)
        return .absent
      }
      claudeFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    }
    defer { close(fd) }

    guard let openedStamp = AgentRecordFile.stamp(of: fd) else {
      claudeFileMeta.removeValue(forKey: sessionId)
      return .unavailable
    }
    var result = scanClaudeTailChunks(fd: fd, fileSize: openedStamp.size, sessionId: sessionId)
    if result == .unavailable, searchesWholeClaudeRecord {
      result = scanWholeClaudeRecord(at: path, sessionId: sessionId)
    }
    if result == .unavailable {
      claudeFileMeta.removeValue(forKey: sessionId)
    } else {
      claudeFileMeta[sessionId] = CachedLookup(stamp: openedStamp, lookup: result)
    }
    return result
  }

  private func scanClaudeTailChunks(fd: Int32, fileSize: off_t, sessionId: String)
    -> AgentRecordLookup<String>
  {
    if fileSize == 0 {
      claudeHasCustomTitle.remove(sessionId)
      return .absent
    }
    for (index, chunkSize) in Self.claudeChunkSizes.enumerated() {
      let readLength = Int(min(Int64(fileSize), Int64(chunkSize)))
      let offset = Int64(fileSize) - Int64(readLength)
      guard
        let data = AgentRecordFile.preadExact(
          fd: fd, offset: off_t(offset), length: readLength)
      else { return .unavailable }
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

  private func scanWholeClaudeRecord(at path: String, sessionId: String)
    -> AgentRecordLookup<String>
  {
    var scan = ClaudeChunkScan(firstCompleteLineOffset: 0)
    let contents = AgentRecordFile.scanLines(at: path, containing: Self.titleMarker) { line in
      Self.consumeClaudeLine(line, relativeStart: 0, sessionId: sessionId, into: &scan)
    }
    guard case .loaded = contents else { return .unavailable }
    return decideClaudeLookup(
      scan: scan, isWholeFile: true, isFinalChunk: true, sessionId: sessionId) ?? .unavailable
  }

  private func decideClaudeLookup(
    scan: ClaudeChunkScan, isWholeFile: Bool, isFinalChunk: Bool, sessionId: String
  ) -> AgentRecordLookup<String>? {
    if isWholeFile {
      if let custom = scan.lastCustom {
        claudeHasCustomTitle.insert(sessionId)
        return .found(custom)
      }
      claudeHasCustomTitle.remove(sessionId)
      return scan.lastAI.map(AgentRecordLookup.found) ?? scan.absence
    }
    if scan.sawCustom {
      if let custom = scan.lastCustom {
        claudeHasCustomTitle.insert(sessionId)
        return .found(custom)
      }
      if scan.sawAI {
        claudeHasCustomTitle.remove(sessionId)
        return scan.lastAI.map(AgentRecordLookup.found) ?? scan.absence
      }
      guard isFinalChunk else { return nil }
      claudeHasCustomTitle.remove(sessionId)
      return scan.absence
    }
    if let ai = scan.lastAI {
      if claudeHasCustomTitle.contains(sessionId) || isNearChunkHead(scan) { return nil }
      return .found(ai)
    }
    if scan.sawAI, isFinalChunk, !claudeHasCustomTitle.contains(sessionId) {
      return scan.absence
    }
    return nil
  }

  private func isNearChunkHead(_ scan: ClaudeChunkScan) -> Bool {
    guard let offset = scan.lastAIOffset else { return false }
    return offset - scan.firstCompleteLineOffset < Self.claudeBoundaryMargin
  }

  private func clearClaudeSessionCache(_ sessionId: String) {
    claudeLocator.forget(sessionId)
    claudeFileMeta.removeValue(forKey: sessionId)
    claudeHasCustomTitle.remove(sessionId)
  }

  private static func parseClaudeChunk(_ data: Data, sessionId: String, isPartialHead: Bool)
    -> ClaudeChunkScan
  {
    let base = data.startIndex
    let end = data.endIndex
    let start: Int
    if isPartialHead {
      guard let nl = data.firstIndex(of: 0x0A) else {
        return ClaudeChunkScan(firstCompleteLineOffset: data.count)
      }
      start = nl + 1
    } else {
      start = base
    }
    var state = ClaudeChunkScan(firstCompleteLineOffset: start - base)
    var cursor = start
    while cursor < end {
      let lineEnd = data[cursor..<end].firstIndex(of: 0x0A) ?? end
      var trimmedEnd = lineEnd
      if trimmedEnd > cursor, data[trimmedEnd - 1] == 0x0D { trimmedEnd -= 1 }
      consumeClaudeLine(
        data[cursor..<trimmedEnd], relativeStart: cursor - base, sessionId: sessionId, into: &state)
      cursor = lineEnd < end ? lineEnd + 1 : end
    }
    return state
  }

  private static func consumeClaudeLine(
    _ line: Data, relativeStart: Int, sessionId: String, into state: inout ClaudeChunkScan
  ) {
    guard line.range(of: customTitleNeedle) != nil || line.range(of: aiTitleNeedle) != nil
    else { return }
    guard let row = try? JSONDecoder().decode(ClaudeTitleRow.self, from: line) else {
      state.hasUnreadableLine = true
      return
    }
    if let rowSessionId = row.sessionId, !rowSessionId.isEmpty, rowSessionId != sessionId { return }
    switch row.type {
    case "custom-title":
      guard let raw = row.customTitle else {
        state.hasUnreadableLine = true
        return
      }
      state.sawCustom = true
      state.lastCustom = TextSanitizer.sanitizeOptionalTitle(raw)
    case "ai-title":
      guard let raw = row.aiTitle else {
        state.hasUnreadableLine = true
        return
      }
      state.sawAI = true
      state.lastAI = TextSanitizer.sanitizeOptionalTitle(raw)
      state.lastAIOffset = state.lastAI == nil ? nil : relativeStart
    default:
      break
    }
  }
}
