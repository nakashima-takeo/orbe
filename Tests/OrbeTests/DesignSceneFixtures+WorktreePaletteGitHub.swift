import SwiftUI

@testable import Orbe

extension DesignSceneFixtures {
  static func worktreePaletteGitHubModel(
    _ edit: (inout [GitHubOpenItem], inout [GitHubOpenItem]) -> Void = { _, _ in }
  ) -> WorktreePaletteModel {
    worktreePaletteModel(
      from: .repository(
        WorktreePaletteRepository.designSample().withDesignGitHub(now: designOpenedAt, edit)))
  }

  static func worktreePaletteAllGitHubModel() -> WorktreePaletteModel {
    worktreePaletteGitHubModel()
  }

  static func worktreePaletteIssuesModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel()
    model.selectCategory(.issues)
    return model
  }

  static func worktreePaletteIssuesAssignedModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesModel()
    model.toggleFilter(.assigned)
    return model
  }

  static func worktreePaletteIssuesFilterFocusModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesModel()
    model.focusFilter(.assigned)
    return model
  }

  static func worktreePaletteIssuesFilterFocusOnModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesAssignedModel()
    model.focusFilter(.assigned)
    return model
  }

  static func worktreePaletteFirstInputOffModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesModel()
    model.toggleFirstInput()
    return model
  }

  static func worktreePalettePullRequestsModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel()
    model.selectCategory(.pullRequests)
    return model
  }

  static func worktreePalettePullRequestsShellModel() -> WorktreePaletteModel {
    let model = worktreePalettePullRequestsModel()
    if let index = model.targets.firstIndex(of: .shell) { model.chooseTarget(at: index) }
    return model
  }

  static func worktreePaletteUnopenableModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel { _, pullRequests in
      pullRequests.insert(
        GitHubOpenItem(
          number: 220, title: "docs: typo in README", updatedAt: designOpenedAt, author: "guest",
          bodyText: "README の誤字を直しました。", assignees: [], labels: [],
          pullRequest: .init(
            isDraft: false, review: nil, checks: nil,
            headRefName: "patch-1", headRepository: GitHubRepoName(nameWithOwner: "guest/orbe"),
            baseRefName: "main", additions: 1, deletions: 1)),
        at: 0)
    }
    model.selectCategory(.pullRequests)
    return model
  }

  static func worktreePaletteChecksPendingModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel { _, pullRequests in
      pullRequests.insert(
        GitHubOpenItem(
          number: 222, title: "feat: run automations from MCP", updatedAt: designOpenedAt,
          author: "me", bodyText: "MCP から自動化を走らせられるようにする。", assignees: [], labels: [],
          pullRequest: .init(
            isDraft: false, review: nil, checks: .pending,
            headRefName: "feat/mcp-automation",
            headRepository: GitHubRepoName(nameWithOwner: "orbe-dev/orbe"), baseRefName: "main",
            additions: 120, deletions: 8)),
        at: 1)
    }
    model.selectCategory(.pullRequests)
    return model
  }

  static func worktreePaletteIssueCannotCreateModel() -> WorktreePaletteModel {
    let repository = WorktreePaletteRepository.designSample { input in
      input.localBranches.append(GitBranch(name: "issue", relativeDate: "9d ago", upstream: nil))
    }
    let model = worktreePaletteModel(
      from: .repository(repository.withDesignGitHub(now: designOpenedAt)))
    model.selectCategory(.issues)
    return model
  }

  static func worktreePaletteGitHubLoadingModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel(from: .designSample)
    model.selectCategory(.issues)
    return model
  }

  static func worktreePaletteGitHubEmptyModel() -> WorktreePaletteModel {
    let model = worktreePaletteGitHubModel { _, pullRequests in pullRequests = [] }
    model.selectCategory(.pullRequests)
    return model
  }

  static func worktreePaletteGitHubUnavailableModel() -> WorktreePaletteModel {
    var repository = WorktreePaletteRepository.designSample()
    repository.gitHub.resolution = .unavailable(.ghUnauthed)
    let model = worktreePaletteModel(from: .repository(repository))
    model.selectCategory(.issues)
    return model
  }

  static func worktreePaletteCrossCategoryModel() -> WorktreePaletteModel {
    let model = worktreePaletteIssuesModel()
    model.query = "mcp-automation"
    model.onQueryChanged()
    return model
  }
}
