import Foundation

/// GUI の起動導線および既定エージェント選択で扱うエージェント候補。
/// 外部 CLI 端末起動専用の `ResolvedAgent` と責務を分離する。
enum AgentLaunchOption: Equatable {
  static let harnessCommand = "harness"

  case cli(ResolvedAgent)
  case harness

  var isCLI: Bool {
    if case .cli = self { return true }
    return false
  }

  var command: String {
    switch self {
    case .cli(let agent): agent.command
    case .harness: Self.harnessCommand
    }
  }

  func displayName(l10n: LocalizationStore) -> String {
    Self.displayName(for: command, l10n: l10n)
  }

  static func displayName(for command: String, l10n: LocalizationStore) -> String {
    command == harnessCommand ? l10n.string(.harnessAgentName) : command
  }
}

/// GUI のエージェント起動候補・既定・初回検出待ちの解決結果（全 GUI 入口の単一真実源）。
struct AgentLaunchResolution: Equatable {
  let options: [AgentLaunchOption]
  let defaultOption: AgentLaunchOption?
  let isDetecting: Bool

  var defaultCommand: String? { defaultOption?.command }
}
