import Foundation

struct WorktreeBranchList: Equatable {
  var main: WorktreeBranchMain?
  var items: [WorktreeBranchItem] = []

  func overlaying(_ pullRequests: [WorktreeBranchKey: WorktreeBranchPRSummary]) -> Self {
    guard !pullRequests.isEmpty else { return self }
    var list = self
    if let branch = main?.branch { list.main?.pullRequest = pullRequests[.local(branch)] }
    for index in list.items.indices {
      list.items[index].pullRequest = list.items[index].key.flatMap { pullRequests[$0] }
    }
    return list
  }
}

struct WorktreeBranchMain: Equatable {
  let path: String
  let branch: String?
  let status: GitWorktreeStatusCounts?
  let sync: WorktreeBranchSync?
  var pullRequest: WorktreeBranchPRSummary?
  let tabs: [WorktreeTabSnapshot]
  let agentStateKind: AgentStateIcon.Kind?
  let isCurrent: Bool
}

struct WorktreeBranchItem: Equatable {
  enum Tier: Equatable {
    case unoccupied
    case notCheckedOut
    case occupied
  }

  let tier: Tier
  let name: String
  let path: String?
  let relativeDate: String?
  let status: GitWorktreeStatusCounts?
  let sync: WorktreeBranchSync?
  var pullRequest: WorktreeBranchPRSummary?
  let tabs: [WorktreeTabSnapshot]
  let agentStateKind: AgentStateIcon.Kind?
  let isCurrent: Bool
  let destination: WorktreeDestination
  let key: WorktreeBranchKey?
}

enum WorktreeBranchKey: Hashable {
  case local(String)
  case remote(String)
}

struct WorktreeBranchPRSummary: Equatable {
  enum State: Equatable {
    case open, merged, closed
  }

  let number: Int
  let state: State
}

extension WorktreeBranchPRSummary {
  init?(_ pullRequests: WorktreeBranchPullRequests) {
    guard let pullRequest = pullRequests.open ?? pullRequests.settled else { return nil }
    number = pullRequest.number
    switch pullRequest.state {
    case "OPEN": state = .open
    case "MERGED": state = .merged
    default: state = .closed
    }
  }
}

struct WorktreeBranchPullRequests {
  let open: GitHubBranchPR?
  let settled: GitHubBranchPR?

  init(_ pullRequests: [GitHubBranchPR]) {
    open = pullRequests.first { $0.state == "OPEN" }
    settled = pullRequests.first { $0.state != "OPEN" }
  }
}
