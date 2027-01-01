import Foundation

enum WorktreeLaunchTarget: Equatable {
  case agent(AgentLaunchOption)
  case shell

  var name: String {
    switch self {
    case .agent(let option): option.command
    case .shell: "shell"
    }
  }

  func displayName(l10n: LocalizationStore) -> String {
    switch self {
    case .agent(let option): option.displayName(l10n: l10n)
    case .shell: "shell"
    }
  }
}
