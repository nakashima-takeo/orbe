import Darwin
import Foundation

func runPromptScript(server: FakeACPServer, session: FakeSession, text: String) -> PromptEnding {
  let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    .filter { $0.hasPrefix("!") }
  var stopReason = "end_turn"
  for line in lines {
    let (command, rest) = splitHeadAndTail(line)
    switch command {
    case "!say":
      emitChunk(server: server, sessionId: session.id, kind: "agent_message_chunk", text: rest)
    case "!say-json":
      emitChunk(
        server: server, sessionId: session.id, kind: "agent_message_chunk",
        text: decodeJSONString(rest))
    case "!thought":
      emitChunk(server: server, sessionId: session.id, kind: "agent_thought_chunk", text: rest)
    case "!echo":
      emitChunk(server: server, sessionId: session.id, kind: "agent_message_chunk", text: text)
    case "!tool-list":
      handleToolList(server: server, session: session)
    case "!tool":
      handleToolCall(server: server, session: session, rest: rest)
    case "!ran":
      handleRan(server: server, sessionId: session.id, title: rest)
    case "!running":
      handleRunning(server: server, sessionId: session.id, rest: rest)
    case "!terminal-delta":
      handleTerminalDelta(server: server, sessionId: session.id, rest: rest)
    case "!delayed-diff":
      handleDelayedDiff(server: server, sessionId: session.id, rest: rest)
    case "!permission":
      let title = rest.isEmpty ? "run command" : rest
      handlePermission(server: server, sessionId: session.id, title: title)
    case "!mcp-permission":
      handleMCPPermission(server: server, sessionId: session.id, rest: rest)
    case "!hang":
      session.waitForCancel()
      return .stop("cancelled")
    case "!config-update":
      handleConfigUpdate(server: server, session: session, requested: rest)
    case "!stop":
      if !rest.isEmpty { stopReason = rest }
    case "!prompt-error", "!prompt-error-on":
      if let ending = promptErrorCommand(command, rest, server, session) { return ending }
    case "!crash":
      handleCrash(rest: rest)
    case "!session-info":
      handleSessionInfo(server: server, session: session)
    case "!usage":
      handleUsage(server: server, sessionId: session.id, rest: rest)
    case "!claude-rate-limit":
      handleClaudeRateLimit(server: server, sessionId: session.id, rest: rest)
    case "!quota-push":
      handleQuotaPush(server: server, json: rest)
    case "!quota-release":
      server.releaseDeferredQuota()
    default:
      runHookScriptCommand(command, rest: rest, server: server, sessionId: session.id)
    }
  }
  return .stop(stopReason)
}

/// `!prompt-error <code> [json]` は常に、`!prompt-error-on <cli>/<model> <code> [json]` は対象の CLI とモデルで
/// 応答するときだけ JSON-RPC エラーで返す。
private func promptErrorCommand(
  _ command: String, _ rest: String, _ server: FakeACPServer, _ session: FakeSession
) -> PromptEnding? {
  guard command == "!prompt-error-on" else { return promptError(rest) }
  let (target, tail) = splitHeadAndTail(rest)
  guard target == "\(server.config.cliStyle.rawValue)/\(session.model)" else { return nil }
  return promptError(tail)
}

func emitChunk(server: FakeACPServer, sessionId: String, kind: String, text: String) {
  server.sendUpdate(
    sessionId: sessionId,
    update: ["sessionUpdate": kind, "content": ["type": "text", "text": text]]
  )
}

private func handleRan(server: FakeACPServer, sessionId: String, title: String) {
  let id = UUID().uuidString
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "tool_call",
      "toolCallId": id,
      "title": title,
      "kind": "execute",
      "status": "in_progress",
    ]
  )
  server.sendUpdate(
    sessionId: sessionId,
    update: ["sessionUpdate": "tool_call_update", "toolCallId": id, "status": "completed"]
  )
}

private func handleRunning(server: FakeACPServer, sessionId: String, rest: String) {
  let (id, title) = splitHeadAndTail(rest)
  guard !id.isEmpty else { return }
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "tool_call",
      "toolCallId": id,
      "title": title,
      "kind": "execute",
      "status": "in_progress",
    ]
  )
}

private func handleTerminalDelta(server: FakeACPServer, sessionId: String, rest: String) {
  let (id, afterId) = splitHeadAndTail(rest)
  let (title, data) = splitHeadAndTail(afterId)
  guard !id.isEmpty else { return }
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "tool_call",
      "toolCallId": id,
      "title": title,
      "kind": "execute",
      "status": "in_progress",
    ]
  )
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "tool_call_update",
      "toolCallId": id,
      "_meta": ["terminal_output_delta": ["data": data]],
    ]
  )
  server.sendUpdate(
    sessionId: sessionId,
    update: ["sessionUpdate": "tool_call_update", "toolCallId": id, "status": "completed"]
  )
}

private func handleDelayedDiff(server: FakeACPServer, sessionId: String, rest: String) {
  let (path, afterPath) = splitHeadAndTail(rest)
  let (oldText, newText) = splitHeadAndTail(afterPath)
  guard !path.isEmpty else { return }
  let id = UUID().uuidString
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "tool_call",
      "toolCallId": id,
      "title": "Write \(path)",
      "kind": "edit",
      "status": "in_progress",
      "content": [["type": "diff", "path": path, "oldText": NSNull(), "newText": newText]],
    ]
  )
  server.sendUpdate(
    sessionId: sessionId,
    update: ["sessionUpdate": "tool_call_update", "toolCallId": id, "status": "completed"]
  )
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "tool_call_update",
      "toolCallId": id,
      "content": [["type": "diff", "path": path, "oldText": oldText, "newText": newText]],
    ]
  )
}

private func handlePermission(server: FakeACPServer, sessionId: String, title: String) {
  let id = UUID().uuidString
  let response = server.sendClientRequest(
    method: "session/request_permission",
    params: [
      "sessionId": sessionId,
      "toolCall": ["toolCallId": id, "title": title, "kind": "execute"],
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

private func handleMCPPermission(server: FakeACPServer, sessionId: String, rest: String) {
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

private func handleConfigUpdate(server: FakeACPServer, session: FakeSession, requested: String) {
  let nextModel = server.resolveModel(requested) ?? requested
  server.setSessionModel(session, to: nextModel)
  server.sendUpdate(
    sessionId: session.id,
    update: [
      "sessionUpdate": "config_option_update",
      "configOptions": server.makeConfigOptions(
        currentModel: nextModel, currentMode: server.currentMode(of: session)),
    ]
  )
}

private func handleCrash(rest: String) -> Never {
  let (codeToken, stderrText) = splitHeadAndTail(rest)
  if !stderrText.isEmpty {
    writeAllFD(STDERR_FILENO, Data(stderrText.utf8))
  }
  Darwin.exit(Int32(codeToken) ?? 1)
}

private func handleSessionInfo(server: FakeACPServer, session: FakeSession) {
  var info: [String: Any] = [
    "sessionId": session.id,
    "resumed": session.resumed,
    "model": server.currentModel(of: session),
    "mode": server.currentMode(of: session),
    "cwd": session.cwd,
    "mcpServers": session.mcpServers,
  ]
  if let systemPrompt = session.systemPrompt { info["systemPrompt"] = systemPrompt }
  if let meta = session.meta { info["_meta"] = meta }
  guard let data = try? JSONSerialization.data(withJSONObject: info, options: [.sortedKeys]),
    let text = String(data: data, encoding: .utf8)
  else {
    return
  }
  emitChunk(server: server, sessionId: session.id, kind: "agent_message_chunk", text: text)
}

private func handleToolList(server: FakeACPServer, session: FakeSession) {
  guard let mcp = session.mcpServer else {
    emitChunk(server: server, sessionId: session.id, kind: "agent_message_chunk", text: "tools: ")
    return
  }
  let response = invokeMCP(config: mcp, method: "tools/list", params: [:])
  let tools = (response?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
  let names = tools.compactMap { $0["name"] as? String }
  emitChunk(
    server: server,
    sessionId: session.id,
    kind: "agent_message_chunk",
    text: "tools: \(names.joined(separator: ","))"
  )
}

private func handleToolCall(server: FakeACPServer, session: FakeSession, rest: String) {
  let (name, rawJSON) = splitHeadAndTail(rest)
  guard !name.isEmpty else { return }
  guard let mcp = session.mcpServer else {
    emitChunk(
      server: server,
      sessionId: session.id,
      kind: "agent_message_chunk",
      text: "tool \(name) error: no mcp server"
    )
    return
  }
  let argsData = Data((rawJSON.isEmpty ? "{}" : rawJSON).utf8)
  let argsObj =
    (try? JSONSerialization.jsonObject(with: argsData, options: [.fragmentsAllowed])) ?? [:]
  let response = invokeMCP(
    config: mcp,
    method: "tools/call",
    params: ["name": name, "arguments": argsObj]
  )
  let message: String
  if let error = response?["error"] as? [String: Any] {
    let text = error["message"] as? String ?? "rpc error"
    message = "tool \(name) error: \(text)"
  } else if let result = response?["result"] as? [String: Any] {
    let isError = result["isError"] as? Bool == true
    let parts = result["content"] as? [[String: Any]] ?? []
    let text = parts.compactMap { $0["text"] as? String }.joined()
    message = "tool \(name) \(isError ? "error" : "ok"): \(text)"
  } else {
    message = "tool \(name) error: no response"
  }
  emitChunk(server: server, sessionId: session.id, kind: "agent_message_chunk", text: message)
}

func splitHeadAndTail(_ text: String) -> (String, String) {
  let trimmed = text.drop(while: { $0 == " " || $0 == "\t" })
  guard let space = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
    return (String(trimmed), "")
  }
  let head = String(trimmed[..<space])
  let tail = String(trimmed[trimmed.index(after: space)...])
  return (head, tail)
}

/// `!usage <used> <size> [costUsd]`
private func handleUsage(server: FakeACPServer, sessionId: String, rest: String) {
  let parts = rest.split(separator: " ").map(String.init)
  guard parts.count >= 2, let used = Int(parts[0]), let size = Int(parts[1]) else { return }
  var update: [String: Any] = ["sessionUpdate": "usage_update", "used": used, "size": size]
  if parts.count >= 3, let amount = Double(parts[2]) {
    update["cost"] = ["amount": amount, "currency": "USD"]
  }
  server.sendUpdate(sessionId: sessionId, update: update)
}

/// `!claude-rate-limit <type> <utilization> <resetsAtEpoch> [status]`
private func handleClaudeRateLimit(server: FakeACPServer, sessionId: String, rest: String) {
  let parts = rest.split(separator: " ").map(String.init)
  guard parts.count >= 3, let utilization = Double(parts[1]), let resetsAt = Int(parts[2])
  else { return }
  let rateLimit: [String: Any] = [
    "status": parts.count >= 4 ? parts[3] : "allowed",
    "rateLimitType": parts[0],
    "utilization": utilization,
    "resetsAt": resetsAt,
  ]
  server.sendUpdate(
    sessionId: sessionId,
    update: [
      "sessionUpdate": "usage_update",
      "used": 0,
      "size": 0,
      "_meta": ["_claude/rateLimit": rateLimit],
    ]
  )
}

/// `!quota-push <json>`（`quota/status_update` 通知の `params`）
private func handleQuotaPush(server: FakeACPServer, json: String) {
  guard let params = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
  else { return }
  server.send(["jsonrpc": "2.0", "method": "quota/status_update", "params": params])
}
