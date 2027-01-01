import Foundation

enum WorktreeStartSource: Equatable {
  case newBranch
  case localBranch(String)
  case remoteBranch(String)
  case item(GitHubItemKind, Int)

  private static let newBranchID = "new"
  private static let localBranchPrefix = "branch:"
  private static let remoteBranchPrefix = "remote:"
  private static let issuePrefix = "issue:"
  private static let pullRequestPrefix = "pr:"

  var id: String {
    switch self {
    case .newBranch: Self.newBranchID
    case .localBranch(let name): Self.localBranchPrefix + name
    case .remoteBranch(let name): Self.remoteBranchPrefix + name
    case .item(.issue, let number): "\(Self.issuePrefix)\(number)"
    case .item(.pr, let number): "\(Self.pullRequestPrefix)\(number)"
    }
  }

  init?(id: String) {
    func value(after prefix: String) -> String? {
      GitRemoteBranchRef.droppingPrefix(prefix, from: id)
    }
    if id == Self.newBranchID {
      self = .newBranch
    } else if let name = value(after: Self.localBranchPrefix) {
      self = .localBranch(name)
    } else if let name = value(after: Self.remoteBranchPrefix) {
      self = .remoteBranch(name)
    } else if let number = value(after: Self.issuePrefix).flatMap(Int.init) {
      self = .item(.issue, number)
    } else if let number = value(after: Self.pullRequestPrefix).flatMap(Int.init) {
      self = .item(.pr, number)
    } else {
      return nil
    }
  }
}
