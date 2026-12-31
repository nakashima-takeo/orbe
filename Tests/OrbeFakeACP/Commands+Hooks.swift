import Foundation

func runHookScriptCommand(
  _ command: String, rest: String, server: FakeACPServer, sessionId: String
) {
  switch command {
  case "!tool-raw":
    handleToolRaw(server: server, sessionId: sessionId, rest: rest)
  case "!tool-raw-delayed":
    handleToolRawDelayed(server: server, sessionId: sessionId, rest: rest)
  case "!tool-output":
    handleToolOutput(server: server, sessionId: sessionId, rest: rest)
  case "!permission-for":
    handlePermissionFor(server: server, sessionId: sessionId, rest: rest)
  case "!permission-custom":
    handlePermissionCustom(server: server, sessionId: sessionId, rest: rest)
  case "!permission-call":
    handlePermissionCall(server: server, sessionId: sessionId, rest: rest)
  case "!permission-cancel":
    handlePermissionCancel(server: server, sessionId: sessionId, rest: rest)
  default:
    break
  }
}

private func handleToolRaw(server: FakeACPServer, sessionId: String, rest: String) {
  let (id, afterId) = splitHeadAndTail(rest)
  let (status, afterStatus) = splitHeadAndTail(afterId)
  let (title, afterTitle) = splitHeadAndTail(afterStatus)
  let (rawInput, rawOutput) = splitHeadAndTail(afterTitle)
  guard !id.isEmpty else { return }
  var call: [String: Any] = [
    "sessionUpdate": "tool_call", "toolCallId": id, "title": title, "kind": "execute",
    "status": "in_progress",
  ]
  call["rawInput"] = decodeJSONValue(rawInput)
  server.sendUpdate(sessionId: sessionId, update: call)
  var update: [String: Any] = ["sessionUpdate": "tool_call_update", "toolCallId": id]
  update["status"] = status.isEmpty ? "completed" : status
  update["rawOutput"] = decodeJSONValue(rawOutput)
  server.sendUpdate(sessionId: sessionId, update: update)
}

private func handleToolRawDelayed(server: FakeACPServer, sessionId: String, rest: String) {
  let (id, afterId) = splitHeadAndTail(rest)
  let (title, rawOutput) = splitHeadAndTail(afterId)
  guard !id.isEmpty else { return }
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "tool_call", "toolCallId": id, "title": title, "kind": "execute",
      "status": "in_progress",
    ])
  server.sendUpdate(
    sessionId: sessionId,
    update: ["sessionUpdate": "tool_call_update", "toolCallId": id, "status": "completed"])
  var late: [String: Any] = ["sessionUpdate": "tool_call_update", "toolCallId": id]
  late["rawOutput"] = decodeJSONValue(rawOutput)
  server.sendUpdate(sessionId: sessionId, update: late)
}

private func handleToolOutput(server: FakeACPServer, sessionId: String, rest: String) {
  let (id, afterId) = splitHeadAndTail(rest)
  let (rawOutput, afterOutput) = splitHeadAndTail(afterId)
  let (text, terminal) = splitHeadAndTail(afterOutput)
  guard !id.isEmpty else { return }
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "tool_call", "toolCallId": id, "title": "read", "kind": "read",
      "status": "in_progress",
    ])
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "tool_call_update", "toolCallId": id,
      "_meta": ["terminal_output_delta": ["data": terminal]],
    ])
  var done: [String: Any] = [
    "sessionUpdate": "tool_call_update", "toolCallId": id, "status": "completed",
    "content": [["type": "content", "content": ["type": "text", "text": text]]],
  ]
  done["rawOutput"] = decodeJSONValue(rawOutput)
  server.sendUpdate(sessionId: sessionId, update: done)
}

private func handlePermissionFor(server: FakeACPServer, sessionId: String, rest: String) {
  let (id, rawTitle) = splitHeadAndTail(rest)
  guard !id.isEmpty else { return }
  let title = rawTitle.isEmpty ? "run command" : rawTitle
  handlePermission(server: server, sessionId: sessionId, id: id, title: title)
}

private func handlePermissionCustom(server: FakeACPServer, sessionId: String, rest: String) {
  let (optionsJSON, afterOptions) = splitHeadAndTail(rest)
  let (title, rawInput) = splitHeadAndTail(afterOptions)
  var toolCall: [String: Any] = [
    "toolCallId": UUID().uuidString, "title": title.isEmpty ? "run command" : title,
    "kind": "execute",
  ]
  toolCall["rawInput"] = decodeJSONValue(rawInput)
  let response = server.sendClientRequest(
    method: "session/request_permission",
    params: [
      "sessionId": sessionId, "toolCall": toolCall,
      "options": decodeJSONValue(optionsJSON) ?? [],
    ])
  emitChunk(
    server: server, sessionId: sessionId, kind: "agent_message_chunk",
    text: "permission: \(extractPermissionOutcome(response))")
}

private func handlePermissionCall(server: FakeACPServer, sessionId: String, rest: String) {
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

private func handlePermissionCancel(server: FakeACPServer, sessionId: String, rest: String) {
  let (readyPath, title) = splitHeadAndTail(rest)
  let response = server.sendClientRequest(
    method: "session/request_permission",
    params: [
      "sessionId": sessionId,
      "toolCall": [
        "toolCallId": UUID().uuidString, "title": title.isEmpty ? "run command" : title,
        "kind": "execute",
      ],
      "options": [
        ["optionId": "allow", "name": "Allow", "kind": "allow_once"],
        ["optionId": "reject", "name": "Reject", "kind": "reject_once"],
      ],
    ]
  ) { requestId in
    DispatchQueue.global().async {
      let deadline = Date().addingTimeInterval(10)
      while !FileManager.default.fileExists(atPath: readyPath), Date() < deadline {
        Thread.sleep(forTimeInterval: 0.01)
      }
      server.send([
        "jsonrpc": "2.0", "method": "$/cancel_request", "params": ["requestId": requestId],
      ])
    }
  }
  emitChunk(
    server: server, sessionId: sessionId, kind: "agent_message_chunk",
    text: "permission: \(extractPermissionOutcome(response))")
}

private func decodeJSONValue(_ text: String) -> Any? {
  guard !text.isEmpty else { return nil }
  return try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
}
