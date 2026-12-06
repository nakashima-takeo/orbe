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

  func isToolOfServer(_ call: HarnessACPToolCallInfo, server: String) -> Bool {
    switch self {
    case .claude:
      guard let toolName = call.meta?["claudeCode"]?["toolName"]?.stringValue else {
        return false
      }
      return toolName.hasPrefix("mcp__\(server)__")
    case .codex:
      return call.rawInput?["server"]?.stringValue == server
    case .agy:
      return call.name?.hasPrefix("mcp_\(server)_") == true
    }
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
