import Foundation
import OrbeSessionLog

func parseHookJSON(_ data: Data) -> [String: Any]? {
  guard !data.isEmpty else { return nil }
  return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

func sessionId(from obj: [String: Any]?, env: [String: String] = [:]) -> String? {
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

func isSubagentReport(_ obj: [String: Any]?) -> Bool {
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

func effectiveState(_ state: String, stdin obj: [String: Any]?) -> String {
  guard state == "done", let obj else { return state }
  let running =
    (obj["background_tasks"] as? [[String: Any]])?
    .contains(where: { ($0["status"] as? String) == "running" }) ?? false
  let notFullyIdle = (obj["fullyIdle"] as? Bool) == false
  return running || notFullyIdle ? "working" : state
}

func agentMessage(state: String, stdin obj: [String: Any]?) -> (text: String, source: String)? {
  guard let obj else { return nil }
  switch state {
  case "waiting":
    if let message = truncateMessage(obj["message"] as? String) {
      return (message, "notification")
    }
    let input =
      obj["tool_input"] as? [String: Any]
      ?? (obj["toolCall"] as? [String: Any])?["args"] as? [String: Any]
    guard let questions = input?["questions"] as? [[String: Any]],
      let question = truncateMessage(questions.first?["question"] as? String)
    else { return nil }
    return (question, "tool")
  case "done":
    return truncateMessage(obj["last_assistant_message"] as? String).map { ($0, "tool") }
  default:
    return nil
  }
}

func endReason(from obj: [String: Any]?) -> String? {
  truncateMessage(obj?["reason"] as? String)
}

func truncateMessage(_ s: String?) -> String? {
  guard let s else { return nil }
  let printable = s.unicodeScalars.filter { $0.value >= 0x20 || $0 == "\n" || $0 == "\t" }
  let trimmed = String(String.UnicodeScalarView(printable))
    .trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty else { return nil }
  return String(trimmed.prefix(1000))
}
