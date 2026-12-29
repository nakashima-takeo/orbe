#if DEBUG
  import Foundation

  final class PrFixtureResults {
    enum Shape {
      case changesRequested
      case running
      case succeeded
      case quiet
    }

    var shape = Shape.changesRequested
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
      let decision: GitHubReviewDecision?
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
