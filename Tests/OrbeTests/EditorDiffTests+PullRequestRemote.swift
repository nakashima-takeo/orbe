@testable import Orbe

extension EditorDiffTests {
  /// 差し替えの GitHub のレビューのやりとり（テストが書き換える）と、届いた書き込み。
  final class Remote {
    var head = ""
    var content: GitHubPullRequestContent?
    var threads: [GitHubPullRequestReview.Thread] = []
    var writes: [FakeReviewRequest] = []
    var failure: GitHubFailure?
    /// GitHub に在る自分の未送信のレビュー（レビューのやりとりの読みの答えと、返信の答えに載る）。
    var pendingReview: GitHubPullRequestReview.PendingReview?
    /// 返信の結果（nil なら `failure` で決まる——`failure` が在れば返信は書かれず、無ければ通る）。
    var replyOutcome: GitHubReplyResult.Outcome?
    /// 真なら書き込みの答えを返さずに `held` に溜める（書き込みの最中を作る）。
    var holds = false
    var held: [() -> Void] = []
    /// 真ならレビューのやりとりの読みの答えを返さずに `heldReviews` に溜める（答えは返す時点の `head` と `threads` で作る）。
    var holdsReviews = false
    var heldReviews: [() -> Void] = []

    /// 未送信のレビュー `pending` を名指しした返信への答え。
    func replyResult(naming pending: String?) -> GitHubReplyResult {
      GitHubReplyResult(
        pendingReview: pendingReview?.id ?? pending,
        outcome: replyOutcome ?? failure.map { .failed($0) } ?? .passed)
    }

    /// 書き込み `request` を受け、答え `answer` を返す（`holds` なら溜める）。
    func receive(_ request: FakeReviewRequest, _ answer: @escaping () -> Void) {
      writes.append(request)
      if holds { held.append(answer) } else { answer() }
    }
  }
}
