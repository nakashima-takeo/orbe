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
