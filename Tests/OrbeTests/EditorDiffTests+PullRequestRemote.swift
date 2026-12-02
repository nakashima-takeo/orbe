@testable import Orbe

extension EditorDiffTests {
  /// 差し替えの GitHub のレビューのやりとり（テストが書き換える）と、届いた書き込み。
  final class Remote {
    var head = ""
    var content: GitHubPullRequestContent?
    var threads: [GitHubPullRequestReview.Thread] = []
    var writes: [FakeReviewRequest] = []
    var failure: GitHubFailure?
    /// 真なら書き込みの答えを返さずに `held` に溜める（書き込みの最中を作る）。
    var holds = false
    var held: [() -> Void] = []
    /// 真ならレビューのやりとりの読みの答えを返さずに `heldReviews` に溜める（答えは返す時点の `head` と `threads` で作る）。
    var holdsReviews = false
    var heldReviews: [() -> Void] = []

    /// 書き込み `request` を受け、答え `answer` を返す（`holds` なら溜める）。
    func receive(_ request: FakeReviewRequest, _ answer: @escaping () -> Void) {
      writes.append(request)
      if holds { held.append(answer) } else { answer() }
    }
  }
}
