import Foundation

/// ハーネスが接続する外部 ACP エージェント CLI の種別と差異テーブル。
enum HarnessAgentKind: String, CaseIterable, Sendable {
  case claude
  case codex
  case agy

  private static let claudeDisallowedTools = [
    "Skill",
    "Agent",
    "Task",
    "AskUserQuestion",
    "SendMessage",
    "EnterPlanMode",
  ]

  var sessionMeta: [String: HarnessJSONValue] {
    switch self {
    case .claude:
      return [
        "claudeCode": .object([
          "options": .object([
            "disallowedTools": .array(Self.claudeDisallowedTools.map(HarnessJSONValue.string))
          ])
        ])
      ]
    case .codex, .agy:
      return [:]
    }
  }

  func isToolOfServer(
    _ call: HarnessACPToolCallInfo,
    server: String,
    exposedTools: Set<String>
  ) -> Bool {
    switch self {
    case .claude:
      let prefix = "mcp__\(server)__"
      guard let toolName = call.meta?["claudeCode"]?["toolName"]?.stringValue,
        toolName.hasPrefix(prefix)
      else {
        return false
      }
      return exposedTools.contains(String(toolName.dropFirst(prefix.count)))
    case .codex:
      guard call.rawInput?["server"]?.stringValue == server,
        let tool = call.rawInput?["tool"]?.stringValue,
        exposedTools.contains(tool)
      else {
        return false
      }
      if let flag = call.meta?["is_mcp_tool_call"] {
        return flag == .bool(true)
      }
      return true
    case .agy:
      let prefix = "mcp_\(server)_"
      guard let name = call.name, name.hasPrefix(prefix) else { return false }
      return exposedTools.contains(String(name.dropFirst(prefix.count)))
    }
  }

  func isPermissionOfServer(
    _ request: HarnessACPPermissionRequest,
    merged: HarnessACPToolCallInfo,
    server: String,
    exposedTools: Set<String>
  ) -> Bool {
    if isToolOfServer(merged, server: server, exposedTools: exposedTools) {
      return true
    }
    guard self == .codex,
      request.meta?["is_mcp_tool_approval"] == .bool(true),
      merged.rawInput?["serverName"]?.stringValue == server
    else {
      return false
    }
    guard let rawTool = merged.rawInput?["tool"] else { return true }
    guard let tool = rawTool.stringValue else { return false }
    return exposedTools.contains(tool)
  }

  func extraOutput(from update: HarnessACPToolCallUpdate) -> String? {
    switch self {
    case .codex:
      return update.meta?["terminal_output_delta"]?["data"]?.stringValue
    case .claude, .agy:
      return nil
    }
  }
}
