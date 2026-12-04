import Foundation

@testable import Orbe

extension WorktreePaletteSource {
  /// 見本の一覧に、origin を追跡する遅れたローカルブランチ 2 本を足したもの。`release/0.9` は ff できる遅れ
  /// （12）、`topic/diverged` は分岐（↑2 ↓5）。最新化の題材。
  static var staleSample: WorktreePaletteSource {
    .repository(
      .designSample { input in
        input.localBranches += [
          GitBranch(
            name: "release/0.9", relativeDate: "1d ago",
            upstream: WorktreePaletteRepository.upstream("release/0.9", ahead: 0, behind: 12)),
          GitBranch(
            name: "topic/diverged", relativeDate: "5d ago",
            upstream: WorktreePaletteRepository.upstream("topic/diverged", ahead: 2, behind: 5)),
        ]
      })
  }
}

extension WorktreePaletteItem {
  /// テストで行を名指す名前（本体はブランチ名、作成・クイック作成は作る名前、git の外はパス、Issue・PR は `#番号`）。
  var label: String {
    switch kind {
    case .directory(let path): path
    case .main(let main): main.branch ?? main.path
    case .quickCreate(let name), .create(let name): name
    case .branch(let item): item.name
    case .issue(let item), .pullRequest(let item, _): "#\(item.number)"
    }
  }

  /// 行の upstream との差（本体とブランチ項目）。
  var sync: WorktreeBranchSync? {
    switch kind {
    case .main(let main): main.sync
    case .branch(let item): item.sync
    case .directory, .quickCreate, .create, .issue, .pullRequest: nil
    }
  }

  /// ブランチ項目の行き先（本体・作成の行は nil）。
  var destination: WorktreeDestination? {
    if case .branch(let item) = kind { return item.destination }
    return nil
  }

  var isMain: Bool {
    if case .main = kind { return true }
    return false
  }

  /// 未 checkout のローカルブランチの行。
  var isLocalBranch: Bool {
    if case .localBranch = destination { return true }
    return false
  }
}

extension WorktreePaletteModel {
  /// ベースの選択肢の材料（一覧の元がリポジトリのときだけ）。
  var baseFacts: WorktreeBaseFacts? { source.repository?.baseFacts }

  /// 見えている行の名前（`label`）の並び。
  var labels: [String] { items.map(\.label) }

  /// provider の組み直しと同じ手順（選択中の行の `action` を覚える → `source` の差し替え →
  /// 選択の復元）。
  func rebuild(_ source: WorktreePaletteSource) {
    let action = selectedItem?.action
    self.source = source
    restoreSelection(matching: action)
  }
}

extension WorktreeBranchPlanner {
  /// 提示時の `fetch --prune` の着地だけを差し替えた材料（作成行の規則も同じ値から組み直る）。
  func with(remoteFetchLanded: Bool) -> Self {
    WorktreeBranchPlanner(
      worktrees: worktrees, localBranches: localBranches, remoteBranches: remoteBranches,
      remoteFetchLanded: remoteFetchLanded, remoteListing: remoteListing,
      pushDefaultRemote: pushDefaultRemote, gitHubState: gitHubState,
      repositoryNames: repositoryNames, worktreeTemplate: newBranchRules.template,
      repoPath: newBranchRules.repoPath)
  }
}

extension GitHubOpenLists {
  /// 何も答えない置き場（リポジトリの解決が着地しない）。GitHub の一覧を見ないテストの provider に渡し、gh を撃たない。
  static func idle() -> GitHubOpenLists {
    GitHubOpenLists(
      source: GitHubOpenLists.Source(
        defaultRepository: { _, _ in }, openItems: { _, _, _, _ in }, reviewRequests: { _, _ in },
        addSelf: { _, _, _, _ in }),
      viewer: GitHubViewer())
  }
}
