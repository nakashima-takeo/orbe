#if DEBUG
  import Foundation

  /// PR のパネルの gallery / flow の、差し替えの GitHub のレビューとチェックの結果。既定はデザインの見本と同じ姿——全体の判定は
  /// 修正依頼で、sora が修正依頼・ren が承認、チェックは失敗 1・成功 3。`shape` で、ほかの姿（実行中・全部成功・チェックも
  /// レビューも無い）に替え、`readFailure` で読みの失敗を返す。先頭のコミットは読むたびに問う（PR に push があると進む）。
  final class PrFixtureResults {
    enum Shape {
      /// 見本の姿。
      case changesRequested
      /// 実行中のチェックが在り、判定はレビュー待ち。
      case running
      /// チェックが全部成功し、承認済み。
      case succeeded
      /// チェックもレビューも無い。
      case quiet
    }

    var shape = Shape.changesRequested
    /// 読みに返す失敗（nil なら答える）。
    var readFailure: GitHubFailure?
    private let head: () -> String

    init(head: @escaping () -> String) {
      self.head = head
    }

    func read() -> Result<GitHubPullRequestResults, GitHubFailure> {
      if let readFailure { return .failure(readFailure) }
      typealias Check = GitHubPullRequestResults.Check
      let check = { (name: String, state: GitHubPullRequestResults.CheckState, seconds: Int?) in
        Check(
          name: name, workflow: "CI", state: state,
          url: "https://github.com/orbe/orbe/actions/runs/1/job/\(name)", duration: seconds)
      }
      let decision: GitHubItemSummary.ReviewDecision?
      var opinions: [GitHubPullRequestResults.Opinion] = []
      let checks: [Check]
      switch shape {
      case .changesRequested:
        decision = .changesRequested
        opinions = [
          .init(author: "sora", verdict: .changesRequested),
          .init(author: "ren", verdict: .approved),
        ]
        checks = [
          check("build-test", .failed, 698), check("lint", .succeeded, 42),
          check("format", .succeeded, 18), check("docs", .succeeded, 34),
        ]
      case .running:
        decision = .reviewRequired
        checks = [
          check("build-test", .running, nil), check("lint", .succeeded, 42),
          check("format", .succeeded, 18), check("docs", .skipped, nil),
        ]
      case .succeeded:
        decision = .approved
        opinions = [.init(author: "ren", verdict: .approved)]
        checks = [
          check("build-test", .succeeded, 698), check("lint", .succeeded, 42),
          check("format", .succeeded, 18), check("docs", .succeeded, 34),
        ]
      case .quiet:
        decision = nil
        checks = []
      }
      var counts = GitHubPullRequestResults.CheckCounts()
      for check in checks { counts[check.state] += 1 }
      return .success(
        GitHubPullRequestResults(
          headCommit: head(), decision: decision, opinions: opinions, unreadOpinions: 0,
          checkCounts: counts, checks: checks, unreadChecks: 0))
    }
  }
#endif
