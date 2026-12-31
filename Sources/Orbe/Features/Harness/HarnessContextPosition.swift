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

extension HarnessAgentKind {
  func contextPositionId(
    after update: [String: HarnessJSONValue], last: String?
  ) -> String? {
    let type = update["sessionUpdate"]?.stringValue
    switch self {
    case .claude, .codex:
      switch type {
      case "cursor_update":
        guard update["capabilities"]?["fork"]?.objectValue != nil else { return last }
        return update["cursorId"]?.stringValue ?? last
      case "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update":
        return nil
      default:
        return last
      }
    case .agy:
      switch type {
      case "agent_message_chunk", "agent_thought_chunk":
        return update["messageId"]?.stringValue ?? last
      default:
        return last
      }
    }
  }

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
