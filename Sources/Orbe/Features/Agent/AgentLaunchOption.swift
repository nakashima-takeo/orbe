import Foundation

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

struct AgentLaunchResolution: Equatable {
  let options: [AgentLaunchOption]
  let defaultOption: AgentLaunchOption?
  let isDetecting: Bool

  var defaultCommand: String? { defaultOption?.command }
}
