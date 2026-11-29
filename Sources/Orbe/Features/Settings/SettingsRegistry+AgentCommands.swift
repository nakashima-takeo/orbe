import Foundation

/// エージェント起動コマンド設定（`agent-command-{claude,codex,agy}`）。
/// root には「エージェントの起動コマンド」1 行へ集約し、3 項目自体は `nonRootIDs` に含める。
extension SettingsRegistry {
  static let agentLaunchCommands: [SettingDescriptor] = [
    launchCommandDescriptor(
      .agentCommandClaude, agent: "claude", labelKey: .settingsAgentCommandClaude),
    launchCommandDescriptor(
      .agentCommandCodex, agent: "codex", labelKey: .settingsAgentCommandCodex),
    launchCommandDescriptor(
      .agentCommandAgy, agent: "agy", labelKey: .settingsAgentCommandAgy),
  ]

  private static func launchCommandDescriptor(
    _ id: SettingID, agent: String, labelKey: L10nKey
  ) -> SettingDescriptor {
    SettingDescriptor(
      id: id, key: "agent-command-\(agent)", labelKey: labelKey, activation: .drillIn,
      defaultValue: { nil }, domain: .launchCommand(agent: agent),
      guiConf: nil,
      display: { v, _ in if case .string(let s) = v { return s } else { return "" } },
      unsetPlaceholderKey: .settingsAgentCmdDefault)
  }
}
