import XCTest

@testable import Orbe

/// PR ごとの状態が、返信の結果に応じて返信の書きかけを消すか残すか。GitHub は差し替えの構造体が答える。
///
/// 壊れると何が起きるか: 解決だけが通らなかった返信の書きかけが残り、同じ返信を二度書く。何も書かれなかった返信（通らなかった・
/// 未送信のレビューが在ってすぐ公開できなかった）の書きかけが消え、利用者が書いた本文を失う。
extension PullRequestStateTests {
  /// 返信の書きかけは、返信が書かれたとき（続く解決だけが通らなかったときも）に消え、何も書かれなかったとき（通らなかった・
  /// 競合）は残る。`sendReply` の呼び手へは結果をそのまま返し、返信は呼び手が選んだ届け方で GitHub へ送る。
  func testAReplyDraftLeavesOnlyWhenTheReplyIsWritten() {
    let thread = GitHubPullRequestReview.Thread(
      id: "T1", path: "a", lines: .at(.new, 1), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false, comments: [])
    let spot = PullRequestState.CommentSpot(
      range: .at(.new, 0), ends: .init(mergeBase: "b", head: "h", renames: [:]),
      basis: .init(old: "", new: ""))
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    gitHub.content = .success(content())
    gitHub.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: "h", pendingReview: nil, threads: [thread]))
    state.reload()
    let cases: [(outcome: GitHubReplyResult.Outcome, kept: Bool)] = [
      (.failed(.timedOut), true), (.pendingReviewExists, true), (.repliedOnly(.unreachable), false),
    ]
    var outcomes: [GitHubReplyResult.Outcome] = []

    for (outcome, kept) in cases {
      state.writeReply("返信", to: thread, from: spot)
      XCTAssertTrue(
        state.sendReply(to: "T1", delivery: .published, resolve: true) { outcomes.append($0) })
      XCTAssertEqual(
        gitHub.reviewWrites.map(\.request),
        [.reply(GitHubReply(thread: "T1", body: "返信", delivery: .published, resolve: true))])
      gitHub.finishReply(outcome)
      XCTAssertEqual(state.commentDrafts.threads["T1"]?.reply != nil, kept, "\(outcome)")
    }
    XCTAssertEqual(outcomes, cases.map(\.outcome))
  }
}
