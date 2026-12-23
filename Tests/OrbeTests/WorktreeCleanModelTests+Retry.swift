import XCTest

@testable import Orbe

/// 掃除の一部失敗画面における単一行再試行（`retryRequests(path:)`）の作用範囲と、着地後のカーソル位置。
///
/// 壊れると何が起きるか: 確認ダイアログの無い行内 `再試行` ボタンから別の失敗行まで意図せず削除される。
/// 成功行や不在パスの指定で削除中へ戻って画面が固まる。未再試行の `.branch` 失敗行の依頼まで書き換わる。
/// 単一行再試行の着地後にカーソルが先頭へ戻り、`o` キーで別の失敗 worktree が開かれる。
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

  /// 単一行再試行の着地後は、再失敗なら対象行にカーソルを保ち（重複着地も冪等）、成功なら元の位置の近傍へ収める。
  /// 全失敗行の再試行は残る全失敗行を返し、着地後は先頭の失敗行へ戻る。
  func testSingleRowRetryLandingTracksTargetAndFullRetryResetsToFirst() {
    let failure = CleanFailure(step: .worktree, log: "fatal: nope")
    let m = makeThreeFailureModel(failure: failure)
    XCTAssertEqual(m.failureTargetPath, "/wt/safe-a", "前提: 初回着地は先頭失敗行")

    XCTAssertEqual(m.retryRequests(path: "/wt/caution").map(\.path), ["/wt/caution"])
    m.markRunning(path: "/wt/caution")
    m.markFinished(path: "/wt/caution", outcome: .failed(failure))
    m.markLanded()
    XCTAssertEqual(m.failureTargetPath, "/wt/caution", "再失敗した対象行へカーソルを置く")

    m.markLanded()
    XCTAssertEqual(m.failureTargetPath, "/wt/caution", "着地済みの重複 markLanded でカーソルを戻さない")

    XCTAssertEqual(m.retryRequests(path: "/wt/caution").map(\.path), ["/wt/caution"])
    m.markFinished(path: "/wt/caution", outcome: .succeeded(branch: nil, pruned: false))
    m.markLanded()
    XCTAssertEqual(m.failureTargetPath, "/wt/safe-b", "末尾行の成功後は直前の末尾へクランプする")

    let all = m.retryRequests()
    XCTAssertEqual(all.map(\.path), ["/wt/safe-a", "/wt/safe-b"], "全件再試行は残る全失敗行を返す")
    XCTAssertEqual(all.map(\.deleteBranch), [true, false], "ブランチを消すかは、確定した依頼のまま")
    m.markFinished(path: "/wt/safe-a", outcome: .failed(failure))
    m.markFinished(path: "/wt/safe-b", outcome: .failed(failure))
    m.markLanded()
    XCTAssertEqual(m.failureTargetPath, "/wt/safe-a", "全件再試行の着地後は先頭失敗行へ戻る")

    let head = makeThreeFailureModel(failure: failure)
    XCTAssertEqual(head.retryRequests(path: "/wt/safe-a").map(\.path), ["/wt/safe-a"])
    head.markFinished(path: "/wt/safe-a", outcome: .succeeded(branch: nil, pruned: false))
    head.markLanded()
    XCTAssertEqual(head.failureTargetPath, "/wt/safe-b", "先頭行の成功後は末尾ではなく元の位置の後続へ収まる")
  }

  private func makeThreeFailureModel(failure: CleanFailure) -> WorktreeCleanModel {
    let model = makeModel()
    model.toggle(at: model.rows[2].id)
    model.beginRun(model.requests())
    for path in ["/wt/safe-a", "/wt/safe-b", "/wt/caution"] {
      model.markFinished(path: path, outcome: .failed(failure))
    }
    model.markLanded()
    return model
  }
}
