import Foundation

struct HarnessContextPosition: Equatable, Sendable {
  let kind: HarnessAgentKind
  let sessionId: String
  let id: String
}

extension HarnessContextPosition {
  static func decode(
    from c: KeyedDecodingContainer<HarnessEntry.EntryCodingKeys>
  ) throws -> HarnessContextPosition {
    HarnessContextPosition(
      kind: try c.decode(HarnessAgentKind.self, forKey: .kind),
      sessionId: try c.decode(String.self, forKey: .sessionId),
      id: try c.decode(String.self, forKey: .position))
  }

  func encode(to c: inout KeyedEncodingContainer<HarnessEntry.EntryCodingKeys>) throws {
    try c.encode(kind, forKey: .kind)
    try c.encode(sessionId, forKey: .sessionId)
    try c.encode(id, forKey: .position)
  }
}

enum HarnessSessionOpening: Equatable, Sendable {
  case new
  case resume(sessionId: String)
  case fork(HarnessContextPosition)
}

struct HarnessTurnContextPosition: Equatable, Sendable {
  private(set) var id: String?
  private var isAtTurnStart = true
  private var isSteered = false

  mutating func steer() {
    isSteered = true
  }

  mutating func follow(_ update: [String: HarnessJSONValue], from kind: HarnessAgentKind) {
    let type = update["sessionUpdate"]?.stringValue
    switch kind {
    case .claude, .codex:
      switch type {
      case "cursor_update":
        guard update["capabilities"]?["fork"]?.objectValue != nil,
          let cursorId = update["cursorId"]?.stringValue
        else { return }
        id = isAtTurnStart ? nil : cursorId
      case "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update":
        id = nil
      default:
        return
      }
      isAtTurnStart = false
    case .agy:
      switch type {
      case "agent_message_chunk", "agent_thought_chunk":
        id = update["messageId"]?.stringValue ?? id
      case "tool_call" where isSteered, "tool_call_update" where isSteered:
        id = nil
      default:
        return
      }
    }
  }
}

extension HarnessAgentKind {
  func forkParams(
    _ params: [String: HarnessJSONValue], at position: HarnessContextPosition
  ) -> [String: HarnessJSONValue] {
    var params = params
    params["sessionId"] = .string(position.sessionId)
    switch self {
    case .claude, .codex:
      params["cursorId"] = .string(position.id)
    case .agy:
      var meta = params["_meta"]?.objectValue ?? [:]
      meta["jetbrains"] = .object([
        "air": .object([
          "fork": .object(["version": .int(1), "messageId": .string(position.id)])
        ])
      ])
      params["_meta"] = .object(meta)
    }
    return params
  }
}
