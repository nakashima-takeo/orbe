import XCTest

@testable import Orbe

extension PullRequestStateTests {
  func testAReplyDraftLeavesOnlyWhenTheReplyPasses() {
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
