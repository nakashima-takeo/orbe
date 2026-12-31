import Foundation
import OrbeSessionLog

final class AgentSentMessageReader {
  static let maxHistoryBytes = 64 * 1024 * 1024
  static let maxCodexConfigBytes = 1024 * 1024
  static let claudeHeadBytes = 256 * 1024

  let roots: AgentRecordRoots
  let claudeLocator: ClaudeSessionLocator

  var claudeHistory = AgentRecordFileCache<AgentRecordRows<[SentMessages.Message]>>()
  var claudeProvesNoSentMessage: [String: AgentRecordFileCache<Bool>] = [:]
  var codexHistory = AgentRecordFileCache<AgentRecordRows<[SentMessages.Message]>>()
  var codexLimitsHistory = AgentRecordFileCache<Bool>()
  var agyInputs: [String: AgentRecordFileCache<AgyInputs>] = [:]

  init(roots: AgentRecordRoots, claudeLocator: ClaudeSessionLocator) {
    self.roots = roots
    self.claudeLocator = claudeLocator
  }

  func lookup(command: String, sessionId: String, cwdHints: [String] = [])
    -> AgentRecordLookup<SentMessages>
  {
    guard AgentSessionId.isSafe(sessionId) else { return .unavailable }
    switch command {
    case "claude": return readClaude(sessionId: sessionId, cwdHints: cwdHints)
    case "codex": return readCodex(sessionId: sessionId)
    case "agy": return readAgy(sessionId: sessionId)
    default: return .unavailable
    }
  }
}
