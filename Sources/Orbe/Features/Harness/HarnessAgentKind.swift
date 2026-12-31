import Foundation

enum HarnessAgentKind: String, CaseIterable, Sendable {
  case claude
  case codex
  case agy

  var registryId: String {
    switch self {
    case .claude: "claude-acp"
    case .codex: "codex-acp"
    case .agy: "antigravity-acp"
    }
  }

  static func from(registryId: String) -> HarnessAgentKind? {
    allCases.first { $0.registryId == registryId }
  }

  var pathExecutable: String {
    switch self {
    case .claude: "claude-agent-acp"
    case .codex: "codex-acp"
    case .agy: "agy"
    }
  }

  var pathArguments: [String] {
    switch self {
    case .claude, .codex: []
    case .agy: ["acp"]
    }
  }

  var defaultAdapterCommand: String {
    ([pathExecutable] + pathArguments).joined(separator: " ")
  }

  var requiredAdapterEnvironment: [String: String] {
    switch self {
    case .codex: ["DISABLE_MCP_CONFIG_FILTERING": "true"]
    case .claude, .agy: [:]
    }
  }

  var managedAdapterEnvironment: [String: String] {
    switch self {
    case .agy: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"]
    case .claude, .codex: [:]
    }
  }

  private static let claudeDisallowedTools = ["EnterPlanMode"]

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
    case .codex:
      return [:]
    case .agy:
      return [
        "antigravity": .object([
          "eagerMcpServers": .array([.string(HarnessMCPServer.serverName)])
        ])
      ]
    }
  }

  func isToolOfServer(
    _ call: HarnessACPToolCallInfo,
    server: String,
    toolNames: Set<String>
  ) -> Bool {
    switch self {
    case .claude:
      let prefix = "mcp__\(server)__"
      guard let toolName = call.meta?["claudeCode"]?["toolName"]?.stringValue,
        toolName.hasPrefix(prefix)
      else {
        return false
      }
      return toolNames.contains(String(toolName.dropFirst(prefix.count)))
    case .codex:
      guard call.rawInput?["server"]?.stringValue == server,
        let tool = call.rawInput?["tool"]?.stringValue,
        toolNames.contains(tool)
      else {
        return false
      }
      if let flag = call.meta?["is_mcp_tool_call"] {
        return flag == .bool(true)
      }
      return true
    case .agy:
      guard let name = call.name else { return false }
      if name == "call_mcp_tool" {
        guard call.rawInput?["ServerName"]?.stringValue == server,
          let tool = call.rawInput?["ToolName"]?.stringValue
        else {
          return false
        }
        return toolNames.contains(tool)
      }
      let prefix = "mcp_\(server)_"
      guard name.hasPrefix(prefix) else { return false }
      return toolNames.contains(String(name.dropFirst(prefix.count)))
    }
  }

  func isPermissionOfServer(
    _ request: HarnessACPPermissionRequest,
    merged: HarnessACPToolCallInfo,
    server: String,
    toolNames: Set<String>,
    allowUnspecifiedTool: Bool
  ) -> Bool {
    if isToolOfServer(merged, server: server, toolNames: toolNames) {
      return true
    }
    guard self == .codex,
      request.meta?["is_mcp_tool_approval"] == .bool(true),
      merged.rawInput?["serverName"]?.stringValue == server
    else {
      return false
    }
    guard let rawTool = merged.rawInput?["tool"] else {
      return allowUnspecifiedTool && !toolNames.isEmpty
    }
    guard let tool = rawTool.stringValue else { return false }
    return toolNames.contains(tool)
  }

  func resolvedHookToolName(_ call: HarnessACPToolCallInfo) -> String {
    let candidates: [String?]
    switch self {
    case .claude:
      candidates = [call.meta?["claudeCode"]?["toolName"]?.stringValue, call.name, call.title]
    case .codex, .agy:
      candidates = [call.name, call.title]
    }
    return candidates.lazy.compactMap { $0 }.first { !$0.isEmpty } ?? "tool"
  }

  func executedCommand(of call: HarnessACPToolCallInfo) -> String? {
    guard call.kind?.lowercased() == "execute" else { return nil }
    let key =
      switch self {
      case .claude, .codex: "command"
      case .agy: "CommandLine"
      }
    return call.rawInput?[key]?.stringValue
  }

  func extraOutput(from update: HarnessACPToolCallUpdate) -> String? {
    switch self {
    case .codex:
      return update.meta?["terminal_output_delta"]?["data"]?.stringValue
    case .claude, .agy:
      return nil
    }
  }

  private var hiddenCommandNames: Set<String> {
    switch self {
    case .claude:
      [
        "model", "usage", "context", "usage-credits", "config", "output-style", "import", "mcp",
        "plugin", "rename", "remote-control", "loop", "steward", "autocompact", "advisor",
        "ultrareview",
      ]
    case .codex:
      ["plan", "status", "logout", "mcp", "skills", "rename", "goal"]
    case .agy:
      ["usage", "schedule"]
    }
  }

  private static let codexEnvironmentNames: Set<String> = [
    "PATH", "HOME", "USER", "SHELL", "PWD", "TMPDIR", "TEMP", "TMP", "LANG", "TERM",
    "XDG_CONFIG_HOME",
  ]

  func cliCommands(from available: [HarnessACPAvailableCommand]) -> [HarnessCLICommand] {
    let hidden = hiddenCommandNames
    let commands = available.compactMap { cliCommand($0, hiding: hidden) }
    var seen: Set<String> = []
    return (commands.filter { !$0.isHidden } + commands.filter(\.isHidden))
      .filter { seen.insert($0.name).inserted }
  }

  private func cliCommand(
    _ available: HarnessACPAvailableCommand, hiding hidden: Set<String>
  ) -> HarnessCLICommand? {
    if self == .codex, available.name.hasPrefix("$") {
      let name = String(available.name.dropFirst())
      guard Self.isCodexSkillMention(name) else { return nil }
      return HarnessCLICommand(
        name: name, description: available.description, invocation: available.name,
        isHidden: false)
    }
    return HarnessCLICommand(
      name: available.name, description: available.description,
      invocation: "/\(available.name)", isHidden: hidden.contains(available.name))
  }

  private static func isCodexSkillMention(_ name: String) -> Bool {
    !name.isEmpty && !codexEnvironmentNames.contains(name.uppercased())
      && name.allSatisfy { character in
        character.isASCII
          && (character.isLetter || character.isNumber || "_-:".contains(character))
      }
  }

  var undeclaredSteeringMethod: HarnessACPSteeringMethod? {
    switch self {
    case .agy: .overlappingPrompt
    case .claude, .codex: nil
    }
  }

  var runsOwnCommandsDuringTurn: Bool {
    switch self {
    case .claude, .agy: true
    case .codex: false
    }
  }

  var approvalModeAppliesOnNextTurn: Bool {
    switch self {
    case .codex, .agy: true
    case .claude: false
    }
  }

  func preferredACPModes(for policy: HarnessApprovalPolicy) -> [String] {
    switch (self, policy) {
    case (.claude, .ask): ["default"]
    case (.claude, .auto): ["auto", "acceptEdits"]
    case (.claude, .never): ["bypassPermissions"]
    case (.codex, .ask): ["workspace-write"]
    case (.codex, .auto): ["agent"]
    case (.codex, .never): ["agent-full-access"]
    case (.agy, .ask): ["default"]
    case (.agy, .auto): ["auto", "accept-edits"]
    case (.agy, .never): ["auto", "accept-edits", "default"]
    }
  }

  func effectiveApprovalPolicy(forACPMode mode: String) -> HarnessApprovalPolicy? {
    switch (self, mode) {
    case (.claude, "default"): .ask
    case (.claude, "auto"), (.claude, "acceptEdits"): .auto
    case (.claude, "bypassPermissions"): .never
    case (.codex, "workspace-write"): .ask
    case (.codex, "agent"): .auto
    case (.codex, "agent-full-access"): .never
    case (.agy, "default"): .ask
    case (.agy, "auto"), (.agy, "accept-edits"): .auto
    default: nil
    }
  }
}
