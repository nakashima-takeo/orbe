import Darwin
import Foundation
import OrbeSessionLog

final class AgentSessionTitleReader {
  static let supportedCommands: Set<String> = ["claude", "codex", "agy"]
  static let claudeChunkSizes = [64 * 1024, 256 * 1024, 1024 * 1024]
  static let claudeBoundaryMargin = 4096
  static let maxCodexIndexBytes = 16 * 1024 * 1024
  static let maxAgyAnnotationBytes = 64 * 1024

  struct CachedLookup {
    let stamp: AgentRecordFile.Stamp
    let lookup: AgentRecordLookup<String>
  }

  let roots: AgentRecordRoots
  let claudeLocator: ClaudeSessionLocator
  let searchesWholeClaudeRecord: Bool

  var claudeFileMeta: [String: CachedLookup] = [:]
  var claudeHasCustomTitle: Set<String> = []
  private var codexIndex = AgentRecordFileCache<[String: String]>()
  private var agyAnnotations: [String: AgentRecordFileCache<AgentRecordLookup<String>>] = [:]

  init(roots: AgentRecordRoots, searchesWholeClaudeRecord: Bool = false) {
    self.roots = roots
    self.searchesWholeClaudeRecord = searchesWholeClaudeRecord
    claudeLocator = ClaudeSessionLocator(projectsDir: roots.claudeProjectsDir)
  }

  static func isSupported(command: String) -> Bool {
    supportedCommands.contains(command)
  }

  func lookup(command: String, sessionId: String, cwdHints: [String] = [])
    -> AgentRecordLookup<String>
  {
    guard AgentSessionId.isSafe(sessionId) else { return .absent }
    switch command {
    case "claude": return readClaude(sessionId: sessionId, cwdHints: cwdHints)
    case "codex": return readCodex(sessionId: sessionId)
    case "agy": return readAgy(sessionId: sessionId)
    default: return .absent
    }
  }

  func agyWatchTarget(sessionId: String) -> String? {
    guard AgentSessionId.isSafe(sessionId) else { return nil }
    return roots.agyAnnotationsDir.appendingPathComponent("\(sessionId).pbtxt").path
  }

  func prune(activeClaudeIds: Set<String>, activeAgyIds: Set<String>) {
    claudeLocator.prune(activeIds: activeClaudeIds)
    claudeFileMeta = claudeFileMeta.filter { activeClaudeIds.contains($0.key) }
    claudeHasCustomTitle.formIntersection(activeClaudeIds)
    agyAnnotations = agyAnnotations.filter { activeAgyIds.contains($0.key) }
  }

  private func readCodex(sessionId: String) -> AgentRecordLookup<String> {
    let index = codexIndex.value(at: roots.codexSessionIndexURL.path) {
      AgentRecordFile.read(at: $0, maxBytes: Self.maxCodexIndexBytes).map(Self.parseCodexIndex)
    }
    switch index {
    case .found(let titles): return titles[sessionId].map(AgentRecordLookup.found) ?? .absent
    case .absent: return .absent
    case .unavailable: return .unavailable
    }
  }

  private func readAgy(sessionId: String) -> AgentRecordLookup<String> {
    let path = roots.agyAnnotationsDir.appendingPathComponent("\(sessionId).pbtxt").path
    let annotation = agyAnnotations[sessionId, default: AgentRecordFileCache()].value(at: path) {
      let parsed = AgentRecordFile.read(at: $0, maxBytes: Self.maxAgyAnnotationBytes)
        .map(Self.parseAgyAnnotation)
      if case .loaded(_, .unavailable) = parsed { return .unavailable }
      return parsed
    }
    switch annotation {
    case .found(let title): return title
    case .absent: return .absent
    case .unavailable: return .unavailable
    }
  }

  private static func parseCodexIndex(_ data: Data) -> [String: String] {
    var titles: [String: String] = [:]
    AgentRecordFile.decodeLines(of: data, as: CodexTitleRow.self) { row in
      guard !row.id.isEmpty else { return }
      titles[row.id] = TextSanitizer.sanitizeOptionalTitle(row.threadName)
    }
    return titles
  }
}

private struct CodexTitleRow: Decodable {
  private enum CodingKeys: String, CodingKey {
    case id
    case threadName = "thread_name"
  }

  let id: String
  let threadName: String
}
