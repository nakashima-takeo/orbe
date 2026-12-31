import Foundation

struct SessionMemory {
  let directory: String

  func begin(_ sessionId: String, params: [String: Any]) {
    let given = params.filter { ["systemPrompt", "_meta"].contains($0.key) }
    let data = try? JSONSerialization.data(withJSONObject: given, options: [.sortedKeys])
    append(["text": data.flatMap { String(data: $0, encoding: .utf8) } ?? ""], to: sessionId)
  }

  func hear(_ text: String, in sessionId: String) {
    append(["text": text], to: sessionId)
  }

  func mark(_ position: String, in sessionId: String) {
    append(["position": position], to: sessionId)
  }

  func contains(_ sessionId: String) -> Bool {
    FileManager.default.fileExists(atPath: path(of: sessionId))
  }

  func fork(_ sourceId: String, at position: String, into sessionId: String) -> Bool {
    let known = rows(of: sourceId)
    guard let end = known.lastIndex(where: { $0["position"] == position }) else { return false }
    for row in known[...end] { append(row, to: sessionId) }
    return true
  }

  func recall(_ sessionId: String) -> String {
    let texts = rows(of: sessionId).compactMap { $0["text"] }
    return "memory: " + texts.joined(separator: " / ").replacingOccurrences(of: "\n", with: " ")
  }

  private func path(of sessionId: String) -> String { "\(directory)/\(sessionId).jsonl" }

  private func append(_ row: [String: String], to sessionId: String) {
    appendJSONLine(path: path(of: sessionId), object: row)
  }

  private func rows(of sessionId: String) -> [[String: String]] {
    let data = FileManager.default.contents(atPath: path(of: sessionId)) ?? Data()
    return data.split(separator: 0x0A).compactMap {
      try? JSONDecoder().decode([String: String].self, from: Data($0))
    }
  }
}

extension FakeACPServer {
  func openMemory(of sessionId: String, method: String, params: [String: Any]) -> Bool {
    guard let memory = config.sessionMemory else { return true }
    switch method {
    case "session/resume":
      return memory.contains(sessionId)
    case "session/fork":
      guard let source = params["sessionId"] as? String, let position = forkPosition(params)
      else { return false }
      return memory.fork(source, at: position, into: sessionId)
    default:
      memory.begin(sessionId, params: params)
      return true
    }
  }

  private func forkPosition(_ params: [String: Any]) -> String? {
    guard config.cliStyle == .agy else { return params["cursorId"] as? String }
    let meta = params["_meta"] as? [String: Any]
    let air = (meta?["jetbrains"] as? [String: Any])?["air"] as? [String: Any]
    let fork = air?["fork"] as? [String: Any]
    return fork?["version"] as? Int == 1 ? fork?["messageId"] as? String : nil
  }

  func recall(_ sessionId: String) -> String {
    config.sessionMemory?.recall(sessionId) ?? ""
  }

  func sendTurnStartPosition(of session: FakeSession) {
    if config.cliStyle != .agy, session.hasOutput { sendCursor("before", sessionId: session.id) }
  }

  func sendTurnEndPosition(of session: FakeSession) {
    switch config.cliStyle {
    case .claude: guard session.hasOutput else { return }
    case .codex: guard session.hasTurnOutput else { return }
    case .agy: return
    }
    sendCursor("after", sessionId: session.id)
  }

  func nextMessageId(in sessionId: String) -> String? {
    guard config.sendsContextPositions, config.cliStyle == .agy else { return nil }
    let messageId = UUID().uuidString
    config.sessionMemory?.mark(messageId, in: sessionId)
    return messageId
  }

  private func sendCursor(_ prefix: String, sessionId: String) {
    guard config.sendsContextPositions, clientDeclaresCursors else { return }
    let position = "\(prefix):\(UUID().uuidString)"
    config.sessionMemory?.mark(position, in: sessionId)
    sendUpdate(
      sessionId: sessionId,
      update: [
        "sessionUpdate": "cursor_update", "cursorId": position,
        "capabilities": ["fork": [String: Any]()],
      ]
    )
  }
}
