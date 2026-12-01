import Foundation

/// PR のレビューとチェックの結果の読み取り。問い合わせ先はリポジトリ名で決まるので、作業ディレクトリはリポジトリに依らない。
/// メインスレッドで返る。
extension GitHubCLI {
  /// PR 1 件のレビューとチェックの結果を、1 回の問い合わせで読む。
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
