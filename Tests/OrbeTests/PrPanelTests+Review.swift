import OrbeTestSupport
import XCTest

@testable import Orbe

extension PrPanelTests {
  func testSubmittingAReviewNeedsABodyUnlessApprovingAndKeepsTheDraftOnFailure() throws {
    let state = try reviewed()
    XCTAssertFalse(state.canSubmitReview(composing: ""), "空のコメントは送れない")
    state.chooseReviewEvent(.requestChanges)
    XCTAssertFalse(state.canSubmitReview(composing: ""), "空の変更の依頼は送れない")
    state.chooseReviewEvent(.approve)
    XCTAssertTrue(state.canSubmitReview(composing: ""), "承認は空でも送れる")
    state.reviewDraft.body = "見ました"
    state.submitReview { _ in }
    XCTAssertEqual(reviewWrites, [.submit(.approve, body: "見ました")])
    XCTAssertEqual(
      state.reviewDraft, PullRequestState.ReviewDraft(), "成功すれば書きかけを空にし、種類を「コメント」に戻す")

    reviewFailure = .unreachable
    state.reviewDraft.body = "直してください"
    state.chooseReviewEvent(.requestChanges)
    state.submitReview { _ in }
    XCTAssertEqual(state.submissionFailure, .unreachable)
    XCTAssertEqual(
      state.reviewDraft, PullRequestState.ReviewDraft(body: "直してください", event: .requestChanges))
  }

  func testPendingCommentsCanBeSubmittedWithoutABody() throws {
    pendingComments = 2
    let state = try reviewed()
    XCTAssertTrue(state.canSubmitReview(composing: ""))
    state.submitReview { _ in }
    XCTAssertEqual(reviewWrites, [.submit(.comment, body: "")])
  }

  func testTheAuthorCannotApproveOrRequestChanges() throws {
    viewerIsAuthor = true
    let state = try reviewed()
    XCTAssertFalse(state.canChoose(.approve))
    XCTAssertFalse(state.canChoose(.requestChanges))
    XCTAssertTrue(state.canChoose(.comment))
    state.chooseReviewEvent(.approve)
    XCTAssertEqual(state.reviewDraft.event, .comment)
  }

  func testCommentedOnlyKeepsTheFilesWithPlaceableThreads() throws {
    threads = [
      thread("T1", path: "src/b.swift", line: 1, comments: 1),
      thread("T2", path: "README.md", line: nil, comments: 1),
    ]
    let state = try reviewed()
    panel.toggleCommentedOnly()
    let ids = { self.panel.layout.items.indices.map(self.panel.layout.id(at:)) }
    XCTAssertEqual(ids(), [.overview, .folder("src"), .file("src/b.swift")], "置けないスレッドは数えない")

    threads.append(thread("T3", path: "README.md", line: 2, comments: 1))
    state.reload()
    pumpMain(
      until: { ids() == [.overview, .folder("src"), .file("src/b.swift"), .file("README.md")] },
      "増えたスレッドのファイルが残る")
  }

  func testABlankBodyCountsAsEmpty() throws {
    let state = try reviewed()
    state.reviewDraft.body = " \n\t "
    XCTAssertFalse(state.canSubmitReview(composing: ""))
    state.chooseReviewEvent(.approve)
    XCTAssertTrue(state.submitReview { _ in })
    XCTAssertEqual(reviewWrites, [.submit(.approve, body: "")])
  }

  func testAReviewOfAnotherHeadCannotBeSubmitted() throws {
    reviewHead = String(repeating: "0", count: 40)
    let state = try reviewed()
    state.chooseReviewEvent(.approve)
    XCTAssertFalse(state.canSubmitReview(composing: ""))
    XCTAssertEqual(state.submissionBlock, .stopped, "揃える読みでも食い違ったので、再読込を促す")
    XCTAssertFalse(state.submitReview { _ in })
    XCTAssertEqual(reviewWrites, [])
  }

  func testAReviewWithoutADiffCannotBeSubmitted() throws {
    head = String(repeating: "1", count: 40)
    reviewHead = head
    let state = try shown()
    pumpMain(
      until: {
        guard state.review != nil, case .failed = state.bounds else { return false }
        return true
      }, "前提: diff の両端を求められない")
    state.chooseReviewEvent(.approve)
    XCTAssertEqual(state.submissionBlock, .noDiff)
    XCTAssertFalse(state.submitReview { _ in })
    XCTAssertEqual(reviewWrites, [])
  }

  func testThreadsOfAPullRequestWithoutADiffAreUnplaceable() throws {
    head = String(repeating: "1", count: 40)
    reviewHead = head
    threads = [
      thread("T_new", path: "README.md", line: 2, comments: 1, pending: true),
      thread("T_old", path: "README.md", line: 2, comments: 1, side: .old, pending: true),
    ]
    let state = try shown()
    pumpMain(
      until: {
        guard state.review != nil, case .failed = state.bounds else { return false }
        return true
      }, "前提: diff の両端を求められない")
    XCTAssertEqual(state.pendingComments.map(\.isPlaceable), [false, false])
    XCTAssertEqual(state.outdatedThreadCount, 2)
    XCTAssertEqual(panel.commentCount(of: "README.md"), 0)
  }

  func testCommentCountsFollowTheDiffEndsThatArriveAfterTheReview() throws {
    threads = [thread("T1", path: "README.md", line: 1, comments: 2, side: .old)]
    let state = try shown()
    pumpMain(until: { state.review != nil }, "前提: レビューのやりとりが届く")
    XCTAssertNil(state.diffEnds, "前提: 両端はまだ求めている")
    XCTAssertEqual(panel.commentCount(of: "README.md"), 0, "両端が分からない間は古い側を数えない")
    let before = panel.rowsVersion
    pumpMain(until: { state.diffEnds != nil }, "両端が揃う")
    XCTAssertNotEqual(panel.rowsVersion, before, "見えている行を描き直す")
    XCTAssertEqual(panel.commentCount(of: "README.md"), 2)
  }

  func testPendingCommentsFollowARenameJudgementThatChangesWithTheSameDiffEnds() throws {
    threads = [thread("T1", path: "README.md", line: 1, comments: 1, side: .old, pending: true)]
    let state = try reviewed()
    let ends = state.diffEnds
    XCTAssertEqual(state.pendingComments.map(\.isPlaceable), [true], "前提: GitHub も手元も rename と見ない")

    renamed = ["README.md"]
    holdsContents = true
    state.reload()
    pumpMain(until: { !self.heldContents.isEmpty }, "前提: 中身の答えを待つ")
    XCTAssertEqual(state.pendingComments.map(\.isPlaceable), [true], "前提: 中身はまだ前の答え")
    holdsContents = false
    for answer in heldContents { answer() }
    XCTAssertEqual(state.changedFiles.change(of: "README.md"), .renamed, "前提: 中身の答えが届く")
    XCTAssertEqual(state.diffEnds, ends, "前提: diff の両端は同じ")
    XCTAssertEqual(state.pendingComments.map(\.isPlaceable), [false])
  }

  private func thread(
    _ id: String, path: String, line: Int?, comments: Int, side: GitHubDiffSide = .new,
    pending: Bool = false
  ) -> GitHubPullRequestReview.Thread {
    GitHubPullRequestReview.Thread(
      id: id, path: path, lines: line.map { .at(side, $0) }, isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: (0..<comments).map {
        .init(id: "\(id)-\($0)", author: "me", body: "本文", createdAt: Date(), isPending: pending)
      })
  }
}
