import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestStateTests {
  private var own: GitHubPullRequestReview.Comment {
    .init(
      id: "C1", author: "me", body: "1 行目\r\n2 行目", createdAt: Date(timeIntervalSince1970: 0),
      isPending: true, canEdit: true, canDelete: true)
  }

  private var thread: GitHubPullRequestReview.Thread {
    .init(
      id: "T1", path: "a", lines: .at(.new, 1), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false, comments: [own])
  }

  private var spot: PullRequestState.CommentSpot {
    .init(
      range: .at(.new, 0), ends: .init(mergeBase: "b", head: "h", renames: [:]),
      basis: .init(old: "", new: ""))
  }

  private func editingState() -> PullRequestState {
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    gitHub.content = .success(content())
    gitHub.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: "h", pendingReview: nil, threads: [thread]))
    state.reload()
    return state
  }

  func testAnEditDraftStartsFromTheBodyWithLineFeedsAndStaysWhenEmptied() {
    let state = editingState()

    state.beginEdit(of: own, in: thread, from: spot)
    XCTAssertEqual(state.commentDrafts.threads["T1"]?.edits["C1"]?.body, "1 行目\n2 行目")
    XCTAssertNil(state.commentDrafts.threads["T1"]?.reply)

    state.writeEdit("", of: "C1", in: "T1")
    XCTAssertEqual(state.commentDrafts.threads["T1"]?.edits["C1"]?.body, "", "空にしても残る")

    state.removeEdit(of: "C1", in: "T1")
    XCTAssertNil(state.commentDrafts.threads["T1"])
  }

  func testSavingAnEditSendsTheDraftAndRemovesItOnlyOnSuccess() {
    let state = editingState()
    state.beginEdit(of: own, in: thread, from: spot)
    state.writeEdit("直した本文", of: "C1", in: "T1")
    var results: [GitHubReviewWriteResult] = []

    XCTAssertTrue(state.sendEdit(of: "C1", in: "T1") { results.append($0) })
    XCTAssertEqual(
      gitHub.reviewWrites.map(\.request), [.write(.updateComment("C1", body: "直した本文"))])
    XCTAssertTrue(state.isWritingReview(.thread("T1")))
    XCTAssertFalse(state.writeReview(.setResolved(thread: "T1", true)) { _ in })
    gitHub.finishReviewWrite(failure: .timedOut)
    XCTAssertEqual(results.map(\.failure), [.timedOut])
    XCTAssertEqual(state.commentDrafts.threads["T1"]?.edits["C1"]?.body, "直した本文")
    XCTAssertEqual(state.editedComments, ["C1"])

    XCTAssertTrue(state.sendEdit(of: "C1", in: "T1") { results.append($0) })
    gitHub.finishReviewWrite()
    XCTAssertEqual(results.map(\.failure), [.timedOut, nil])
    XCTAssertNil(state.commentDrafts.threads["T1"])
    XCTAssertEqual(state.editedComments, [])
    XCTAssertFalse(state.sendEdit(of: "C1", in: "T1") { _ in }, "書きかけが無ければ受け付けない")
  }

  func testDeletingACommentRemovesItsEditDraft() {
    let state = editingState()
    state.beginEdit(of: own, in: thread, from: spot)

    XCTAssertTrue(state.deleteComment("C1", in: "T1") { _ in })
    XCTAssertEqual(gitHub.reviewWrites.map(\.request), [.write(.deleteComment("C1"))])
    XCTAssertNotNil(state.commentDrafts.threads["T1"]?.edits["C1"], "通るまでは残る")
    gitHub.finishReviewWrite()

    XCTAssertNil(state.commentDrafts.threads["T1"])
  }
}
