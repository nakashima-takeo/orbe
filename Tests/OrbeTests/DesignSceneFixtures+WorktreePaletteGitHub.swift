import SwiftUI

@testable import Orbe

/// worktree パレットの Issue・PR の画面（見本の Issues / PRs / すべて）の fixture。見本の一覧の元に、見本の
/// Issue・PR の一覧を取り終えた GitHub の部分を足して組む。
extension DesignSceneFixtures {
  /// 見本の Issue・PR を足した一覧の元で開いたところ。`edit` で一覧に手を入れられる。
  static func worktreePaletteGitHubModel(
    _ edit: (inout [GitHubOpenItem], inout [GitHubOpenItem]) -> Void = { _, _ in }
  ) -> WorktreePaletteModel {
    worktreePaletteModel(
      from: .repository(
        WorktreePaletteRepository.designSample().withDesignGitHub(now: designOpenedAt, edit)))
  }

  /// すべて・空入力（Branches の後に Issues と Pull requests の欄）。
  static func worktreePaletteAllGitHubModel() -> WorktreePaletteModel {
    worktreePaletteGitHubModel()
  }

  /// Issues（見本の「Issues」）。先頭の #221 が選ばれ、`issue/221` はまだ無いので下部プレビューにベースの並びが出る。
  static func worktreePaletteIssuesModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel()
    model.selectCategory(.issues)
    return model
  }

  /// Issues で「担当が自分」の札をオンにしたところ。
  static func worktreePaletteIssuesAssignedModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesModel()
    model.toggleFilter(.assigned)
    return model
  }

  /// Issues で先頭フィルター（オフ）にキーボードフォーカスがあるところ。
  static func worktreePaletteIssuesFilterFocusModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesModel()
    model.focusFilter(.assigned)
    return model
  }

  /// Issues で先頭フィルター（オン）にキーボードフォーカスがあるところ。
  static func worktreePaletteIssuesFilterFocusOnModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesAssignedModel()
    model.focusFilter(.assigned)
    return model
  }

  /// Issues で `⌘I` を押し、最初の入力を渡さない状態にしたところ。
  static func worktreePaletteFirstInputOffModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesModel()
    model.toggleFirstInput()
    return model
  }

  /// PRs（見本の「PRs」）。先頭の #218 が選ばれ、head のブランチを開く。
  static func worktreePalettePullRequestsModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel()
    model.selectCategory(.pullRequests)
    return model
  }

  /// PRs で起動先を shell にしたところ（「プロンプトに渡す」が出ない）。
  static func worktreePalettePullRequestsShellModel() -> WorktreePaletteModel {
    let model = worktreePalettePullRequestsModel()
    if let index = model.targets.firstIndex(of: .shell) { model.chooseTarget(at: index) }
    return model
  }

  /// 手元の remote に無い fork の PR を選んだところ（行が減光して「開けない」の札、プレビューとフッターに理由）。
  static func worktreePaletteUnopenableModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel { _, pullRequests in
      pullRequests.insert(
        GitHubOpenItem(
          number: 220, title: "docs: typo in README", updatedAt: designOpenedAt, author: "guest",
          bodyText: "README の誤字を直しました。", assignees: [], labels: [],
          pullRequest: .init(
            isDraft: false, review: nil, checks: nil, reviewers: [], teams: [],
            headRefName: "patch-1", headRepository: GitHubRepoName(nameWithOwner: "guest/orbe"),
            baseRefName: "main", additions: 1, deletions: 1)),
        at: 0)
    }
    model.selectCategory(.pullRequests)
    return model
  }

  /// CI 実行中の PR を足した PRs（通過・失敗・実行中の 3 つの札を並べて見比べる）。
  static func worktreePaletteChecksPendingModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel { _, pullRequests in
      pullRequests.insert(
        GitHubOpenItem(
          number: 222, title: "feat: run automations from MCP", updatedAt: designOpenedAt,
          author: "me", bodyText: "MCP から自動化を走らせられるようにする。", assignees: [], labels: [],
          pullRequest: .init(
            isDraft: false, review: nil, checks: .pending, reviewers: [], teams: [],
            headRefName: "feat/mcp-automation",
            headRepository: GitHubRepoName(nameWithOwner: "orbe-dev/orbe"), baseRefName: "main",
            additions: 120, deletions: 8)),
        at: 1)
    }
    model.selectCategory(.pullRequests)
    return model
  }

  /// ローカルに `issue` ブランチがあり、`issue/221` を作れない Issue を選んだところ（プレビューとフッターに理由）。
  static func worktreePaletteIssueCannotCreateModel() -> WorktreePaletteModel {
    let repository = WorktreePaletteRepository.designSample { input in
      input.localBranches.append(GitBranch(name: "issue", relativeDate: "9d ago", upstream: nil))
    }
    let model = worktreePaletteModel(
      from: .repository(repository.withDesignGitHub(now: designOpenedAt)))
    model.selectCategory(.issues)
    return model
  }

  /// GitHub の一覧がまだ届いていない Issues（札の並びに「読み込み中…」、一覧はスケルトン行）。
  static func worktreePaletteGitHubLoadingModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel(from: .designSample)
    model.selectCategory(.issues)
    return model
  }

  /// open な PR が 0 件の PRs。
  static func worktreePaletteGitHubEmptyModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel { _, pullRequests in pullRequests = [] }
    model.selectCategory(.pullRequests)
    return model
  }

  /// gh が認証されていない Issues。
  static func worktreePaletteGitHubUnavailableModel() -> WorktreePaletteModel {
    var repository = WorktreePaletteRepository.designSample()
    repository.gitHub.resolution = .unavailable(.ghUnauthed)
    let model = worktreePaletteModel(from: .repository(repository))
    model.selectCategory(.issues)
    return model
  }

  /// Issues でブランチ名だけに一致する語を打ったところ（すべてへの案内）。
  static func worktreePaletteCrossCategoryModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesModel()
    model.query = "mcp-automation"
    model.onQueryChanged()
    return model
  }
}
