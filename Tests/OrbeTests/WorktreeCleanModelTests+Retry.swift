import XCTest

@testable import Orbe

/// 掃除の一部失敗画面における単一行再試行（`retryRequests(path:)`）の作用範囲。
///
/// 壊れると何が起きるか: 確認ダイアログの無い行内 `再試行` ボタンから別の失敗行まで意図せず削除される。
/// 成功行や不在パスの指定で削除中へ戻って画面が固まる。未再試行の `.branch` 失敗行の依頼まで書き換わる。
@MainActor
extension WorktreeCleanModelTests {

  /// `path` を指定した再試行はその失敗行だけを返し、他の失敗行（理由・生ログ・`worktreeAlreadyRemoved`）と
  /// 成功行をそのまま残す。非失敗パス・不在パス・削除中では空を返して状態を変えない。
  func testRetryWithPathTargetsOnlyThatFailureAndKeepsOthers() throws {
    let m = makeModel()
    m.toggle(at: m.rows[2].id)
    m.chooseBranch(.delete)
    m.beginRun(m.requests())
    let failureA = CleanFailure(step: .branch, log: "error: ref locked a")
    let failureC = CleanFailure(step: .branch, log: "error: ref locked c")
    m.markFinished(path: "/wt/safe-a", outcome: .failed(failureA))
    m.markFinished(path: "/wt/safe-b", outcome: .succeeded(branch: nil, pruned: true))
    m.markFinished(path: "/wt/caution", outcome: .failed(failureC))
    m.markLanded()
    m.move(1)
    XCTAssertEqual(m.failureTargetPath, "/wt/caution", "前提: 2 件目の失敗行にカーソル")
    let beforeToken = m.runToken

    XCTAssertTrue(m.retryRequests(path: "/wt/safe-b").isEmpty, "成功行は再試行しない")
    XCTAssertTrue(m.retryRequests(path: "/wt/missing").isEmpty, "不在パスは再試行しない")
    XCTAssertEqual(m.phase, .failed, "空振りで削除中へ戻らない")
    XCTAssertTrue(m.runToken === beforeToken, "空振りでトークンを張り直さない")
    XCTAssertEqual(m.failureTargetPath, "/wt/caution", "空振りでカーソルを動かさない")

    let retry = m.retryRequests(path: "/wt/safe-a")

    XCTAssertEqual(retry.map(\.path), ["/wt/safe-a"], "指定した 1 行だけを返す")
    XCTAssertEqual(retry.map(\.worktreeAlreadyRemoved), [true])
    XCTAssertEqual(m.phase, .deleting)
    XCTAssertFalse(m.runToken === beforeToken, "トークンを張り直す")
    XCTAssertEqual(m.doneCount, 1, "成功行は残る")
    let run = try XCTUnwrap(m.run)
    let cautionIndex = try XCTUnwrap(run.requests.firstIndex { $0.path == "/wt/caution" })
    XCTAssertEqual(run.states[cautionIndex], .failed(failureC), "他の失敗行は理由と生ログを保つ")
    XCTAssertFalse(
      run.requests[cautionIndex].worktreeAlreadyRemoved, "指定していない .branch 失敗行は書き換えない")

    XCTAssertTrue(m.retryRequests(path: "/wt/caution").isEmpty, "削除中は受け付けない")
  }
}
