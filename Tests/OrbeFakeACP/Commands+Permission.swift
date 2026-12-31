import Foundation

func handlePermission(
  server: FakeACPServer, sessionId: String, id: String = UUID().uuidString, title: String
) {
  let response = requestPermission(server: server, sessionId: sessionId, id: id, title: title)
  emitChunk(
    server: server,
    sessionId: sessionId,
    kind: "agent_message_chunk",
    text: "permission: \(extractPermissionOutcome(response))"
  )
}

func handlePermissionOpen(server: FakeACPServer, sessionId: String, title: String) {
  let sent = DispatchSemaphore(value: 0)
  Thread.detachNewThread {
    _ = requestPermission(
      server: server, sessionId: sessionId, id: UUID().uuidString, title: title,
      onSent: { _ in sent.signal() })
  }
  sent.wait()
}

private func requestPermission(
  server: FakeACPServer, sessionId: String, id: String, title: String,
  onSent: ((Int) -> Void)? = nil
) -> [String: Any]? {
  server.countHandlingPermissions(1)
  let response = server.sendClientRequest(
    method: "session/request_permission",
    params: [
      "sessionId": sessionId,
      "toolCall": ["toolCallId": id, "title": title, "kind": "execute"],
      "options": defaultPermissionOptions(),
    ],
    onSent: onSent
  )
  guard server.config.cliStyle == .agy else {
    server.countHandlingPermissions(-1)
    return response
  }
  usleep(20_000)
  server.countHandlingPermissions(-1)
  server.sendUpdate(
    sessionId: sessionId,
    update: ["sessionUpdate": "tool_call_update", "toolCallId": id, "status": "in_progress"])
  return response
}

func handlePermissionCall(server: FakeACPServer, sessionId: String, rest: String) {
  guard var toolCall = decodeJSONValue(rest) as? [String: Any] else { return }
  toolCall["toolCallId"] = UUID().uuidString
  let response = server.sendClientRequest(
    method: "session/request_permission",
    params: [
      "sessionId": sessionId, "toolCall": toolCall, "options": defaultPermissionOptions(),
    ])
  emitChunk(
    server: server, sessionId: sessionId, kind: "agent_message_chunk",
    text: "permission: \(extractPermissionOutcome(response))")
}

func handleMCPPermission(server: FakeACPServer, sessionId: String, rest: String) {
  let (serverName, toolName) = splitHeadAndTail(rest)
  guard !serverName.isEmpty, !toolName.isEmpty else { return }
  let id = UUID().uuidString
  var notifyUpdate: [String: Any] = [
    "sessionUpdate": "tool_call",
    "toolCallId": id,
    "title": toolName,
    "kind": "other",
    "status": "pending",
  ]
  var requestToolCall: [String: Any] = [
    "toolCallId": id,
    "title": toolName,
    "kind": "other",
    "status": "pending",
  ]
  switch server.config.cliStyle {
  case .claude:
    notifyUpdate["_meta"] = ["claudeCode": ["toolName": "mcp__\(serverName)__\(toolName)"]]
  case .codex:
    let rawInput = ["server": serverName, "tool": toolName]
    notifyUpdate["rawInput"] = rawInput
    requestToolCall["rawInput"] = rawInput
  case .agy:
    let prefixed = "mcp_\(serverName)_\(toolName)"
    notifyUpdate["name"] = prefixed
    requestToolCall["name"] = prefixed
  }
  server.sendUpdate(sessionId: sessionId, update: notifyUpdate)
  let response = server.sendClientRequest(
    method: "session/request_permission",
    params: [
      "sessionId": sessionId,
      "toolCall": requestToolCall,
      "options": defaultPermissionOptions(),
    ]
  )
  emitChunk(
    server: server,
    sessionId: sessionId,
    kind: "agent_message_chunk",
    text: "permission: \(extractPermissionOutcome(response))"
  )
}

private func defaultPermissionOptions() -> [[String: Any]] {
  [
    ["optionId": "allow", "name": "Allow", "kind": "allow_once"],
    ["optionId": "reject", "name": "Reject", "kind": "reject_once"],
  ]
}

func extractPermissionOutcome(_ response: [String: Any]?) -> String {
  guard let result = response?["result"] as? [String: Any],
    let outcome = result["outcome"] as? [String: Any],
    outcome["outcome"] as? String == "selected",
    let optionId = outcome["optionId"] as? String
  else {
    return "cancelled"
  }
  return optionId
}
