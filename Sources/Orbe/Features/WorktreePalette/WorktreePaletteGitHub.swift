import Foundation

struct WorktreePaletteGitHub: Equatable {
  var resolution: GitHubOpenLists.Resolution = .resolving
  var repo: GitHubRepoName?
  var issues = GitHubOpenLists.List()
  var pullRequests = GitHubOpenLists.List()
  var reviewRequests: Set<Int>?
  var login: String?
  var pullRequestPlans: [Int: WorktreeBranchPlan] = [:]
  var branchPullRequests: [WorktreeBranchKey: WorktreeBranchPRSummary] = [:]

  func list(_ kind: GitHubItemKind) -> GitHubOpenLists.List {
    kind == .issue ? issues : pullRequests
  }

  static func pullRequestPlans(
    _ pullRequests: [GitHubOpenItem], in repo: GitHubRepoName, planner: WorktreeBranchPlanner
  ) -> [Int: WorktreeBranchPlan] {
    var plans: [Int: WorktreeBranchPlan] = [:]
    for item in pullRequests {
      guard let subject = WorktreeBranchSubject(item, in: repo) else { continue }
      plans[item.number] = planner.plan(for: subject)
    }
    return plans
  }
}

enum WorktreePaletteGitHubNote: Equatable {
  case loading
  case unavailable(GitHubRepositoryUnavailable)
  case failed(GitHubItemKind)
  case empty(GitHubItemKind)
  case filteredEmpty(GitHubItemKind)
}

struct WorktreePaletteChipBar: Equatable {
  enum Status: Equatable {
    case loading
    case stale
  }

  struct Chip: Equatable {
    let filter: GitHubItemFilter
    let count: Int?
    let isOn: Bool
  }

  let kind: GitHubItemKind
  let chips: [Chip]
  let repository: String?
  let status: Status?
}
