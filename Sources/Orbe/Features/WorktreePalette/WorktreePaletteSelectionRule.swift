import Foundation

enum WorktreePaletteSelectionRule {
  static func index(
    in items: [WorktreePaletteItem], query: String, category: WorktreePaletteCategory,
    queryKind: WorktreeQueryKind?
  ) -> Int {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return items.firstIndex { !$0.isCreate } ?? 0
    }
    if let index = exactNumberIndex(in: items, queryKind: queryKind) { return index }
    let gitHubRow = items.firstIndex { $0.gitHubItem != nil }
    let createRow = items.firstIndex(where: \.isCreate)
    switch category {
    case .issues, .pullRequests:
      return gitHubRow ?? createRow ?? 0
    case .all, .branches, .clean:
      if case .existing(let name) = queryKind,
        let index = items.firstIndex(where: { $0.isBranch(named: name) })
      {
        return index
      }
      if let index = items.firstIndex(where: \.isBranchRow) { return index }
      return createRow ?? gitHubRow ?? 0
    }
  }

  static func exactNumberIndex(in items: [WorktreePaletteItem], queryKind: WorktreeQueryKind?)
    -> Int?
  {
    guard case .number(let digits) = queryKind, let number = Int(digits) else { return nil }
    return items.firstIndex { $0.gitHubItem?.number == number }
  }
}

extension WorktreePaletteItem {
  func isBranch(named name: String) -> Bool {
    switch kind {
    case .main(let main): main.branch == name
    case .branch(let item):
      if item.name == name {
        true
      } else if case .remoteBranch = item.destination {
        GitBranch.localName(fromRemote: item.name) == name
      } else {
        false
      }
    case .directory, .quickCreate, .create, .issue, .pullRequest: false
    }
  }
}
