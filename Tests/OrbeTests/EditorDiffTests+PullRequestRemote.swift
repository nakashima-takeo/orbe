@testable import Orbe

extension EditorDiffTests {
  final class Remote {
    var head = ""
    var content: GitHubPullRequestContent?
    var threads: [GitHubPullRequestReview.Thread] = []
    var writes: [FakeReviewRequest] = []
    var failure: GitHubFailure?
    var pendingReview: GitHubPullRequestReview.PendingReview?
    var replyOutcome: GitHubReplyResult.Outcome?
    var holds = false
    var held: [() -> Void] = []
    var holdsReviews = false
    var heldReviews: [() -> Void] = []

    func replyResult(naming pending: String?) -> GitHubReplyResult {
      GitHubReplyResult(
        pendingReview: pendingReview?.id ?? pending,
        outcome: replyOutcome ?? failure.map { .failed($0) } ?? .passed)
    }

    func receive(_ request: FakeReviewRequest, _ answer: @escaping () -> Void) {
      writes.append(request)
      if holds { held.append(answer) } else { answer() }
    }
  }
}
