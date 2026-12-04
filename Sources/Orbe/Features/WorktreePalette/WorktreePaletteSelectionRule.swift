import Foundation

/// 入力の規則による選択（純関数）。入力が空なら先頭の行。入力があれば、Issues・PRs では一致した項目の先頭、無ければ
/// 作成行。すべて・Branches では、既存一致ならその名前のブランチの行、一致したブランチの行（本体を含む）の先頭、番号の
/// 入力なら番号が一致した Issue・PR、作成行、一致した Issue・PR の先頭の順——タイトルやラベルの部分一致で当たる項目は、
/// 新しいブランチを作るつもりの ↵ で選ばれない。
enum WorktreePaletteSelectionRule {
  static func index(
    in items: [WorktreePaletteItem], query: String, category: WorktreePaletteCategory,
    queryKind: WorktreeQueryKind?
  ) -> Int {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return items.firstIndex { !$0.isCreate } ?? 0
    }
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
      if case .number(let digits) = queryKind, let number = Int(digits),
        let index = items.firstIndex(where: { $0.gitHubItem?.number == number })
      {
        return index
      }
      return createRow ?? gitHubRow ?? 0
    }
  }
}

extension WorktreePaletteItem {
  /// その名前のブランチの行か（本体が checkout しているブランチ・ブランチ名・リモートブランチが作るローカル名）。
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
