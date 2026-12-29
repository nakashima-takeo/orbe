import Foundation

extension GitHubCLI {
  func pullRequestResults(
    _ id: GitHubItemID,
    completion: @escaping (Result<GitHubPullRequestResults, GitHubFailure>) -> Void
  ) {
    queue.async {
      let result: Result<GitHubPullRequestResults, GitHubFailure> =
        self.resolveGh().map { gh in
          let response: Result<GitHubResultsQuery.Response, GitHubFailure> = self.decodeSync(
            gh, GitHubResultsQuery.arguments(id), cwd: NSHomeDirectory())
          return response.map(\.results)
        } ?? .failure(.reason(""))
      DispatchQueue.main.async { completion(result) }
    }
  }
}
