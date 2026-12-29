import Foundation

struct GitHubItemID: Hashable {
  let repo: GitHubRepoName
  let number: Int

  init?(repo: String, number: Int) {
    let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, number >= 1,
      parts.allSatisfy({ part in
        !part.isEmpty
          && part.unicodeScalars.allSatisfy {
            $0.isASCII
              && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0))
          }
      })
    else { return nil }
    self.repo = GitHubRepoName(nameWithOwner: repo)
    self.number = number
  }

  init?(pullRequestURL url: String) {
    guard let components = URLComponents(string: url), components.host == "github.com" else {
      return nil
    }
    let parts = components.path.split(separator: "/")
    guard parts.count == 4, parts[2] == "pull", let number = Int(parts[3]) else { return nil }
    self.init(repo: "\(parts[0])/\(parts[1])", number: number)
  }

  func url(kind: GitHubItemKind) -> URL {
    URL(string: "https://github.com/\(repo.value)/\(kind == .issue ? "issues" : "pull")/\(number)")!
  }
}

enum GitHubItemKind: Equatable {
  case issue
  case pr
}

enum GitHubPullRequestState: String, Equatable {
  case open = "OPEN"
  case closed = "CLOSED"
  case merged = "MERGED"
}

enum GitHubReviewDecision: String, Equatable {
  case reviewRequired = "REVIEW_REQUIRED"
  case approved = "APPROVED"
  case changesRequested = "CHANGES_REQUESTED"
}

enum GitHubCheckRollup: Equatable {
  case success, failure, pending
}

struct GitHubLastCommit: Decodable {
  private let nodes: [LastCommitNode?]?

  var checks: GitHubCheckRollup? {
    switch nodes?.last??.commit.statusCheckRollup?.state {
    case "SUCCESS": .success
    case "FAILURE", "ERROR": .failure
    case "PENDING", "EXPECTED": .pending
    default: nil
    }
  }
}

private struct LastCommitNode: Decodable {
  struct Commit: Decodable { let statusCheckRollup: CheckRollup? }
  let commit: Commit
}

private struct CheckRollup: Decodable {
  let state: String
}
