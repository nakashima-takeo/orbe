import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR ごとの状態が持つ、自分のコメントの編集の書きかけと、コメントの本文の更新・削除の書き込み。GitHub は差し替えの構造体が
/// 答える。
///
/// 壊れると何が起きるか: 「編集」を押した欄に、改行の字が CRLF の本文が入る。本文を空にしただけで編集の書きかけが消える。
/// 保存が通った後も書きかけが残る・通らなかったのに消える。編集・削除が走っている間に、同じスレッドへ次の書き込みを送る。
/// 保存していない編集があるコメントに、レビューのポップアップで「編集中」と出ない・保存した後も「編集中」と出続ける。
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

  /// 中身と、スレッド `thread` を持つレビューのやりとりを読み終え、見ている者がいる状態。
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

  /// 編集の書きかけは、改行を LF に揃えた今の本文で始まり、本文を空にしても残る。「キャンセル」で消え、返信も編集も無くなった
  /// スレッドの書きかけは無くなる。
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

  /// 保存は、編集の書きかけの本文をそのコメントの本文として送る。走っている間は、同じスレッドへの次の書き込みを受け付けない。
  /// 通らなければ書きかけが残り、通れば消える。レビューのポップアップが「編集中」の札を出すために読む、編集の書きかけが
  /// あるコメントの id も、書きかけが在る間だけ在る。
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

  /// 削除は、コメントを名指しして送り、通ったら、そのコメントの編集の書きかけも消す。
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
