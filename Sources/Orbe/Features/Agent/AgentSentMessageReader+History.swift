import Foundation

extension AgentSentMessageReader {
  // https://code.claude.com/docs/en/commands のうち、Claude に作業をさせず CLI 自身が処理するもの。
  private static let claudeCLICommands: Set<String> = [
    "/access", "/add-dir", "/advisor", "/agents", "/allowed-tools", "/android", "/app",
    "/artifacts", "/autocompact", "/background", "/bashes", "/bg", "/branch", "/buddy", "/bug",
    "/cd", "/changelog", "/checkpoint", "/chrome", "/clear", "/color", "/compact", "/config",
    "/context", "/continue", "/copy", "/cost", "/design-login", "/desktop", "/diff", "/effort",
    "/exit", "/export", "/fast", "/feedback", "/focus", "/fork", "/heapdump", "/help", "/hooks",
    "/ide", "/import", "/install-github-app", "/install-slack-app", "/ios", "/keybindings",
    "/list-agents", "/login", "/logout", "/mcp", "/memory", "/mobile", "/model", "/new",
    "/notifications", "/output-style", "/passes", "/peers", "/permissions", "/plugin", "/powerup",
    "/privacy-settings", "/project", "/quit", "/radio", "/rate-limit-options", "/rc", "/recap",
    "/release-notes", "/reload-plugins", "/reload-skills", "/remote-control", "/remote-env",
    "/rename", "/reset", "/restart", "/resume", "/rewind", "/sandbox", "/scroll-speed",
    "/settings", "/setup-bedrock", "/setup-vertex", "/share", "/skill-doctor", "/skills", "/stats",
    "/status", "/stickers", "/stop", "/tags", "/tasks", "/teleport", "/terminal-setup", "/theme",
    "/tp", "/tui", "/undo", "/update", "/upgrade", "/usage", "/usage-credits", "/vim", "/voice",
    "/web-setup", "/workflows",
  ]

  func readClaude(sessionId: String, cwdHints: [String]) -> AgentRecordLookup<SentMessages> {
    let history = claudeHistory.value(at: roots.claudeHistoryURL.path) {
      AgentRecordFile.read(at: $0, maxBytes: Self.maxHistoryBytes).map(Self.parseClaudeHistory)
    }
    guard case .found(let rows) = history else { return .unavailable }
    let messages = rows.bySession[sessionId]
    if let sent = SentMessages(messages ?? []) { return .found(sent) }
    if rows.hasUnreadableLine(of: sessionId) { return .unavailable }
    if messages != nil { return .absent }
    return lookUpUnrecordedClaudeMessage(sessionId: sessionId, cwdHints: cwdHints)
  }

  func readCodex(sessionId: String) -> AgentRecordLookup<SentMessages> {
    let history = codexHistory.value(at: roots.codexHistoryURL.path) {
      AgentRecordFile.read(at: $0, maxBytes: Self.maxHistoryBytes).map(Self.parseCodexHistory)
    }
    guard case .found(let rows) = history else { return .unavailable }
    if let sent = SentMessages(rows.bySession[sessionId] ?? []) { return .found(sent) }
    if rows.hasUnreadableLine(of: sessionId) { return .unavailable }
    let limitsHistory = codexLimitsHistory.value(at: roots.codexConfigURL.path) {
      AgentRecordFile.read(at: $0, maxBytes: Self.maxCodexConfigBytes).map(Self.setsCodexHistory)
    }
    switch limitsHistory {
    case .found(false), .absent: return .absent
    case .found(true), .unavailable: return .unavailable
    }
  }

  private func lookUpUnrecordedClaudeMessage(sessionId: String, cwdHints: [String])
    -> AgentRecordLookup<SentMessages>
  {
    switch claudeLocator.locate(sessionId: sessionId, cwdHints: cwdHints) {
    case .missing: return .absent
    case .error: return .unavailable
    case .found(let path):
      let provesNoSentMessage = claudeProvesNoSentMessage[
        sessionId, default: AgentRecordFileCache()
      ].value(at: path) {
        AgentRecordFile.readHead(at: $0, maxBytes: Self.claudeHeadBytes)
          .map(Self.provesNoClaudeSentMessage)
      }
      switch provesNoSentMessage {
      case .found(true), .absent: return .absent
      case .found(false), .unavailable: return .unavailable
      }
    }
  }

  private static func parseClaudeHistory(_ data: Data) -> AgentRecordRows<[SentMessages.Message]> {
    AgentRecordRows(data, as: ClaudeHistoryRow.self) { row, sessions in
      var messages = sessions[row.sessionId] ?? []
      let sentAt = Date(timeIntervalSince1970: row.timestamp / 1000)
      if !isClaudeCLICommand(row.display),
        let message = SentMessages.Message(typedText(in: row.display), sentAt: sentAt)
      {
        messages.append(message)
      }
      sessions[row.sessionId] = messages
    }
  }

  private static func typedText(in display: String) -> String {
    guard display.hasPrefix("["),
      let marks = display.prefixMatch(of: #/(?:\[(?:Pasted text|Image) #\d+[^\]]*\]\s*)+/#),
      marks.range.upperBound < display.endIndex
    else { return display }
    return String(display[marks.range.upperBound...])
  }

  private static func parseCodexHistory(_ data: Data) -> AgentRecordRows<[SentMessages.Message]> {
    AgentRecordRows(data, as: CodexHistoryRow.self) { row, sessions in
      let sentAt = Date(timeIntervalSince1970: row.ts)
      if let message = SentMessages.Message(row.text, sentAt: sentAt) {
        sessions[row.sessionId, default: []].append(message)
      }
    }
  }

  private static func setsCodexHistory(_ data: Data) -> Bool {
    guard let config = String(bytes: data, encoding: .utf8) else { return true }
    return config.split(whereSeparator: \.isNewline).contains { line in
      line.drop { $0.isWhitespace || "[\"'".contains($0) }.hasPrefix("history")
    }
  }

  private static func provesNoClaudeSentMessage(_ head: Data) -> Bool {
    var hasSentMessage = false
    var isNonInteractive = false
    let unreadableLines = AgentRecordFile.decodeLines(of: head, as: ClaudeTranscriptRow.self) {
      if $0.entrypoint == "sdk-cli" {
        isNonInteractive = true
      } else if $0.isSentByHuman, let text = $0.text, !isClaudeCLIOutput(text) {
        hasSentMessage = true
      }
    }
    if hasSentMessage { return false }
    return isNonInteractive || (head.count < claudeHeadBytes && unreadableLines.isEmpty)
  }

  private static func isClaudeCLICommand(_ text: String) -> Bool {
    text.split(maxSplits: 1, whereSeparator: \.isWhitespace).first
      .map { claudeCLICommands.contains(String($0)) } ?? false
  }

  private static func isClaudeCLIOutput(_ text: String) -> Bool {
    if text.hasPrefix("<local-command-") { return true }
    return text.firstMatch(of: #/<command-name>(.*?)</command-name>/#)
      .map { isClaudeCLICommand(String($0.1)) } ?? false
  }
}

private struct ClaudeHistoryRow: Decodable {
  let display: String
  let timestamp: Double
  let sessionId: String
}

private struct CodexHistoryRow: Decodable {
  private enum CodingKeys: String, CodingKey {
    case sessionId = "session_id"
    case ts
    case text
  }

  let sessionId: String
  let ts: Double
  let text: String
}

private struct ClaudeTranscriptRow: Decodable {
  private enum CodingKeys: String, CodingKey {
    case type, isMeta, isSidechain, toolUseResult, origin, entrypoint, message
  }

  private struct Origin: Decodable { let kind: String }

  private struct Message: Decodable { let content: Content }

  private struct Block: Decodable {
    let type: String
    let text: String?
  }

  private enum Content: Decodable {
    case text(String)
    case blocks([Block])

    init(from decoder: Decoder) throws {
      let container = try decoder.singleValueContainer()
      if let text = try? container.decode(String.self) {
        self = .text(text)
      } else {
        self = .blocks(try container.decode([Block].self))
      }
    }
  }

  let isSentByHuman: Bool
  let entrypoint: String?
  let text: String?

  init(from decoder: Decoder) throws {
    let row = try decoder.container(keyedBy: CodingKeys.self)
    entrypoint = try row.decodeIfPresent(String.self, forKey: .entrypoint)
    guard try row.decode(String.self, forKey: .type) == "user" else {
      isSentByHuman = false
      text = nil
      return
    }
    let origin = try row.decodeIfPresent(Origin.self, forKey: .origin)
    isSentByHuman =
      try row.decodeIfPresent(Bool.self, forKey: .isMeta) != true
      && row.decodeIfPresent(Bool.self, forKey: .isSidechain) != true
      && !row.contains(.toolUseResult)
      && (origin == nil || origin?.kind == "human")
    switch try row.decode(Message.self, forKey: .message).content {
    case .text(let text): self.text = text
    case .blocks(let blocks): text = blocks.first { $0.type == "text" }?.text
    }
  }
}
