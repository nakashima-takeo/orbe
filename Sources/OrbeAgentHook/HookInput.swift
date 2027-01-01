import Foundation
import OrbeSessionLog
import OrbeTerminalWire

public func parseHookJSON(_ data: Data) -> [String: Any]? {
  guard !data.isEmpty else { return nil }
  return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

public func sessionId(from obj: [String: Any]?, env: [String: String] = [:]) -> String? {
  let candidate =
    [
      obj?["session_id"] as? String, obj?["conversationId"] as? String,
      env["ANTIGRAVITY_CONVERSATION_ID"],
    ]
    .compactMap { $0 }
    .first { !$0.isEmpty }
  guard let candidate, AgentSessionId.isSafe(candidate) else { return nil }
  return candidate
}

public func toolName(from obj: [String: Any]?) -> String? {
  (obj?["tool_name"] as? String).flatMap(AgentReportText.sanitized)
}

public func subagentId(from obj: [String: Any]?) -> String? {
  (obj?["agent_id"] as? String).flatMap { AgentSessionId.isSafe($0) ? $0 : nil }
}

public func isSubagentReport(_ obj: [String: Any]?) -> Bool {
  guard let obj else { return false }
  if let id = obj["agent_id"] as? String, !id.isEmpty { return true }
  if let cid = obj["conversationId"] as? String, !cid.isEmpty,
    let rcid = obj["rootConversationId"] as? String, !rcid.isEmpty,
    cid != rcid
  {
    return true
  }
  return false
}
