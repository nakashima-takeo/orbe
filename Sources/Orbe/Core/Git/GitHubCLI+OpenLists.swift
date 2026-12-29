import Foundation

extension GitHubCLI {
  func defaultRepository(
    root: String,
    completion: @escaping (Result<GitHubRepoName, GitHubRepositoryUnavailable>) -> Void
  ) {
    probe(cwd: root, isGitHub: true) { availability in
      switch availability {
      case .ghMissing: return completion(.failure(.ghMissing))
      case .ghUnauthed: return completion(.failure(.ghUnauthed))
      case .ready, .notGitHub: break
      }
      self.queue.async {
        let response: DefaultRepositoryResponse? = self.resolveGh().flatMap {
          self.fetchSync($0, Self.defaultRepositoryArguments, cwd: root)
        }
        let result: Result<GitHubRepoName, GitHubRepositoryUnavailable> =
          response.flatMap { response in
            GitHubRepoName.isGitHub(remoteURL: response.url)
              ? .success(GitHubRepoName(nameWithOwner: response.nameWithOwner)) : nil
          } ?? .failure(.notFound)
        DispatchQueue.main.async { completion(result) }
      }
    }
  }

  static let defaultRepositoryArguments = ["repo", "view", "--json", "nameWithOwner,url"]

  static let openIssueLimit = 1000
  static let openPullRequestLimit = 500
  static let openIssuePageSize = 100
  static let openPullRequestPageSize = 20

  func openIssues(
    repo: GitHubRepoName, page: @escaping ([GitHubOpenItem]) -> Void,
    finished: @escaping (Bool) -> Void
  ) {
    fetchPages(
      limit: Self.openIssueLimit, pageSize: Self.openIssuePageSize,
      arguments: { Self.openIssuesPageArguments(repo: repo, first: $0, after: $1) }, page: page,
      finished: finished)
  }

  func openPullRequests(
    repo: GitHubRepoName, page: @escaping ([GitHubOpenItem]) -> Void,
    finished: @escaping (Bool) -> Void
  ) {
    fetchPages(
      limit: Self.openPullRequestLimit, pageSize: Self.openPullRequestPageSize,
      arguments: { Self.openPullRequestsPageArguments(repo: repo, first: $0, after: $1) },
      page: page, finished: finished)
  }

  private static let openItemFields =
    "__typename number title updatedAt author{login} bodyText assignees(first:10){nodes{login}}"

  static func openIssuesPageArguments(repo: GitHubRepoName, first: Int, after: String?)
    -> [String]
  {
    openListPageArguments(
      repo: repo, connection: "issues", fields: openItemFields + " labels(first:10){nodes{name}}",
      first: first, after: after)
  }

  static func openPullRequestsPageArguments(repo: GitHubRepoName, first: Int, after: String?)
    -> [String]
  {
    openListPageArguments(
      repo: repo, connection: "pullRequests",
      fields: openItemFields + " isDraft reviewDecision headRefName baseRefName "
        + "headRepository{name} headRepositoryOwner{login} additions deletions "
        + "commits(last:1){nodes{commit{statusCheckRollup{state}}}}",
      first: first, after: after)
  }

  private static func openListPageArguments(
    repo: GitHubRepoName, connection: String, fields: String, first: Int, after: String?
  ) -> [String] {
    let query = """
      query($owner:String!,$name:String!,$first:Int!,$endCursor:String){\
      repository(owner:$owner,name:$name){\
      \(connection)(states:OPEN,first:$first,after:$endCursor,\
      orderBy:{field:CREATED_AT,direction:DESC}){\
      nodes{\(fields)} pageInfo{hasNextPage endCursor}}}}
      """
    var args = [
      "api", "graphql", "--hostname", "github.com", "-f", "query=\(query)", "-f",
      "owner=\(repo.owner)", "-f", "name=\(repo.name)", "-F", "first=\(first)",
    ]
    if let after { args += ["-f", "endCursor=\(after)"] }
    return args + ["--jq", ".data.repository.\(connection) | {nodes, pageInfo}"]
  }

  static let reviewRequestLimit = 100

  func reviewRequests(
    repo: GitHubRepoName, completion: @escaping (GitHubReviewRequests?) -> Void
  ) {
    queue.async {
      let response: ReviewRequestsResponse? = self.resolveGh().flatMap {
        self.fetchSync($0, Self.reviewRequestsArguments(repo), cwd: NSHomeDirectory())
      }
      let result = response?.data.map { data in
        GitHubReviewRequests(
          login: data.viewer.login, numbers: Set(data.search.nodes.compactMap { $0?.number }))
      }
      DispatchQueue.main.async { completion(result) }
    }
  }

  static func reviewRequestsArguments(_ repo: GitHubRepoName) -> [String] {
    [
      "api", "graphql", "--hostname", "github.com", "-f",
      "query=query($q:String!){viewer{login} "
        + "search(query:$q,type:ISSUE,first:\(reviewRequestLimit)){nodes{...on PullRequest{number}}}}",
      "-f", "q=repo:\(repo.value) is:pr is:open review-requested:@me",
    ]
  }

  private func fetchPages<T: Decodable>(
    limit: Int, pageSize: Int, arguments: @escaping (Int, String?) -> [String],
    page: @escaping ([T]) -> Void, finished: @escaping (Bool) -> Void
  ) {
    queue.async {
      guard let gh = self.resolveGh() else {
        DispatchQueue.main.async { finished(false) }
        return
      }
      var fetched = 0
      var cursor: String?
      while true {
        let first = min(pageSize, limit - fetched)
        guard
          let result: GitHubPage<T> = self.fetchSync(
            gh, arguments(first, cursor), cwd: NSHomeDirectory())
        else {
          DispatchQueue.main.async { finished(false) }
          return
        }
        fetched += result.nodes.count
        DispatchQueue.main.async { page(result.nodes) }
        guard result.pageInfo.hasNextPage, !result.nodes.isEmpty, fetched < limit,
          let next = result.pageInfo.endCursor
        else { break }
        cursor = next
      }
      DispatchQueue.main.async { finished(true) }
    }
  }
}

private struct DefaultRepositoryResponse: Decodable {
  let nameWithOwner: String
  let url: String
}

private struct ReviewRequestsResponse: Decodable {
  let data: ReviewRequestsData?
}

private struct ReviewRequestsData: Decodable {
  struct Search: Decodable { let nodes: [SearchNode?] }
  let viewer: UserLogin
  let search: Search
}

private struct SearchNode: Decodable {
  let number: Int?
}

private struct UserLogin: Decodable {
  let login: String
}

enum GitHubRepositoryUnavailable: Error, Equatable {
  case ghMissing, ghUnauthed
  case notFound
}

struct GitHubReviewRequests: Equatable {
  let login: String
  let numbers: Set<Int>
}
