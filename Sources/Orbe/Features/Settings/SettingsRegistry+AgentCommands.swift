import Foundation

/// エージェント起動コマンド設定（`agent-command-{claude,codex,agy}`）と
/// ハーネス ACP アダプタコマンド設定（`harness-adapter-command-{claude,codex,agy}`）。
/// いずれも `nonRootIDs` に含める。
extension SettingsRegistry {
  static let agentLaunchCommands: [SettingDescriptor] = [
    launchCommandDescriptor(
      .agentCommandClaude, key: "agent-command-claude",
      defaultCommand: AgentLaunchCommand.defaultCommand(for: "claude"),
      labelKey: .settingsAgentCommandClaude),
    launchCommandDescriptor(
      .agentCommandCodex, key: "agent-command-codex",
      defaultCommand: AgentLaunchCommand.defaultCommand(for: "codex"),
      labelKey: .settingsAgentCommandCodex),
    launchCommandDescriptor(
      .agentCommandAgy, key: "agent-command-agy",
      defaultCommand: AgentLaunchCommand.defaultCommand(for: "agy"),
      labelKey: .settingsAgentCommandAgy),
  ]

  static let harnessAdapterCommands: [SettingDescriptor] = [
    launchCommandDescriptor(
      .harnessAdapterCommandClaude, key: "harness-adapter-command-claude",
      defaultCommand: HarnessAgentKind.claude.defaultAdapterCommand,
      labelKey: .settingsHarnessAdapterCommandClaude),
    launchCommandDescriptor(
      .harnessAdapterCommandCodex, key: "harness-adapter-command-codex",
      defaultCommand: HarnessAgentKind.codex.defaultAdapterCommand,
      labelKey: .settingsHarnessAdapterCommandCodex),
    launchCommandDescriptor(
      .harnessAdapterCommandAgy, key: "harness-adapter-command-agy",
      defaultCommand: HarnessAgentKind.agy.defaultAdapterCommand,
      labelKey: .settingsHarnessAdapterCommandAgy),
  ]

  private static func launchCommandDescriptor(
    _ id: SettingID, key: String, defaultCommand: String, labelKey: L10nKey
  ) -> SettingDescriptor {
    SettingDescriptor(
      id: id, key: key, labelKey: labelKey, activation: .drillIn,
      defaultValue: { nil }, domain: .launchCommand(defaultCommand: defaultCommand),
      guiConf: nil,
      display: { v, _ in if case .string(let s) = v { return s } else { return "" } },
      unsetPlaceholderKey: .settingsAgentCmdDefault)
  }
}
