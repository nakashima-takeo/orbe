import Foundation

enum WorktreePaletteAction: Equatable {
  case open(WorktreeDestination)
  case createBranch(name: String)
  case startItem(kind: GitHubItemKind, number: Int)
}

enum WorktreePaletteSubscreen {
  case refresh(WorktreePaletteRefreshModel)
  case basePicker(WorktreeBasePickerModel)
}

enum WorktreePaletteMode: Equatable {
  case list, clean
  case refresh
  case basePicker
}

enum WorktreePaletteCategory: CaseIterable, Equatable {
  case all, branches, issues, pullRequests, clean
}

enum WorktreePalettePane: Equatable {
  case list, rail, filter(GitHubItemFilter)
}

enum WorktreePaletteTarget: Equatable {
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
