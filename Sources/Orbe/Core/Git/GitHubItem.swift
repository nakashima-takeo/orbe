import Foundation

/// GitHub の Issue か PR を 1 つ指す同一性。Issue と PR は 1 つのリポジトリの中で番号の空間を共有するので、
/// 同じリポジトリの同じ番号は同じ項目であり、等値はリポジトリと番号だけで決まる（種別を含めない）。
struct GitHubItemID: Hashable {
  let repo: GitHubRepoName
  let number: Int

  /// `repo` は `owner/name`（各段は英数字・`-`・`_`・`.` で空でない）、`number` は 1 以上だけを受ける。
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

  /// PR のページの URL（`https://github.com/owner/name/pull/230`）から読む。読めなければ nil。
  init?(pullRequestURL url: String) {
    guard let components = URLComponents(string: url), components.host == "github.com" else {
      return nil
    }
    let parts = components.path.split(separator: "/")
    guard parts.count == 4, parts[2] == "pull", let number = Int(parts[3]) else { return nil }
    self.init(repo: "\(parts[0])/\(parts[1])", number: number)
  }

  /// GitHub のページ。GitHub は名前の大小文字を区別せず、issues と pull の取り違えもリダイレクトするので、
  /// 持っている種別と小文字の名前のままで開ける。
  func url(kind: GitHubItemKind) -> URL {
    URL(string: "https://github.com/\(repo.value)/\(kind == .issue ? "issues" : "pull")/\(number)")!
  }
}

/// Issue か PR か。
enum GitHubItemKind: Equatable {
  case issue
  case pr
}

/// PR の状態（GraphQL の `state`）。
enum GitHubPullRequestState: String, Equatable {
  case open = "OPEN"
  case closed = "CLOSED"
  case merged = "MERGED"
}

/// PR のレビュー状態（GraphQL の `reviewDecision`）。
enum GitHubReviewDecision: String, Equatable {
  case reviewRequired = "REVIEW_REQUIRED"
  case approved = "APPROVED"
  case changesRequested = "CHANGES_REQUESTED"
}

/// 最後のコミットの CI の集約状態。
enum GitHubCheckRollup: Equatable {
  case success, failure, pending
}

/// `commits(last:1){nodes{commit{statusCheckRollup{state}}}}`。最後のコミットの CI の集約を読む。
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
