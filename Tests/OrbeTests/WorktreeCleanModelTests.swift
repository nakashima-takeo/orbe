import XCTest

@testable import Orbe

/// 掃除の画面の状態と操作（`WorktreeCleanModel`）。キーの意味はモデルが持つのでモデルを直接呼び出す。
@MainActor
final class WorktreeCleanModelTests: OrbeTestCase {

  /// safe 2 行（うち 1 行は prunable）・caution 1 行・inUse 1 行。
  func makeModel() -> WorktreeCleanModel {
    let model = WorktreeCleanModel()
    model.apply(rows: makeRows())
    return model
  }

  private func makeRows() -> [CleanRow] {
    WorktreeCleanClassifier.classify(
      [
        WorktreeCleanFacts(
          path: "/wt/safe-a", branch: "feat/a", head: "aaa", track: .gone,
          openPR: .none, status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
          containment: .patchEquivalent(target: "main"),
          operation: .none),
        WorktreeCleanFacts(
          path: "/wt/safe-b", branch: "feat/b", head: "bbb", isPrunable: true, track: .gone,
          openPR: .none, containment: .patchEquivalent(target: "main")),
        WorktreeCleanFacts(
          path: "/wt/caution", branch: "feat/c", head: "ccc", track: .gone,
          openPR: .none, status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
          containment: .unmerged(count: 6),
          operation: .none),
        WorktreeCleanFacts(path: "/repo", branch: "main", head: "ddd", isMain: true, openPR: .none),
      ])
  }

  func testInitialState() {
    let m = makeModel()
    XCTAssertEqual(m.rows.map(\.name), ["safe-a", "safe-b", "caution", "repo"])
    XCTAssertEqual(m.selectableRows.map(\.name), ["safe-a", "safe-b", "caution"], "inUse は対象外")
    XCTAssertTrue(m.isChecked(m.rows[0]), "安全群は全チェック済みで開く")
    XCTAssertTrue(m.isChecked(m.rows[1]))
    XCTAssertFalse(m.isChecked(m.rows[2]), "確認行は未選択")
    XCTAssertEqual(m.branchChoice(of: m.rows[2]), .keep, "ブランチの扱いの既定は残す")
    XCTAssertEqual(m.cursor, 0, "カーソルは選択可能行の先頭")
    XCTAssertEqual(m.phase, .selecting)
    XCTAssertEqual(m.selectedCount, 2)
    XCTAssertTrue(m.canExecute)
  }

  func testMoveSkipsInUseAndWraps() {
    let m = makeModel()
    m.move(1)
    m.move(1)
    XCTAssertEqual(m.cursorRow?.name, "caution")
    m.move(1)
    XCTAssertEqual(m.cursorRow?.name, "safe-a", "inUse を飛ばして先頭へ wrap")
    m.move(-1)
    XCTAssertEqual(m.cursorRow?.name, "caution", "先頭で上 → 末尾へ wrap")
  }

  /// 確認行はチェックするとブランチの扱いを選べるようになり、扱いは `残す` で始まる。安全行は選ばない。
  func testCheckEnablesTheBranchChoiceAndDefaultsToKeep() {
    let m = makeModel()
    let caution = m.rows[2]
    XCTAssertFalse(m.canChooseBranch(caution), "未選択では選べない")
    m.toggle(at: caution.id)
    XCTAssertTrue(m.canChooseBranch(caution))
    XCTAssertEqual(m.branchChoice(of: caution), .keep)
    XCTAssertFalse(m.showsBranchDeletion(caution), "`残す` の間は行に印を出さない")
    XCTAssertFalse(m.canChooseBranch(m.rows[0]), "安全行はチェック済みでも選ばない")
  }

  /// ブランチを持たない行（detached）には選ぶものが無い。
  func testDetachedRowHasNoBranchChoice() {
    let m = WorktreeCleanModel()
    m.apply(
      rows: WorktreeCleanClassifier.classify(
        [
          WorktreeCleanFacts(
            path: "/wt/detached", head: "eee",
            openPR: .none, status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
            containment: .patchEquivalent(target: "main"), operation: .none)
        ]))
    m.toggleAtCursor()
    XCTAssertTrue(m.isChecked(m.rows[0]))
    XCTAssertFalse(m.canChooseBranch(m.rows[0]))
  }

  /// ⇧⇥ は**チェックした確認行だけ**で `残す` ⇄ `削除` を切り替える（チェックしていない行に、見えない状態を
  /// 持たせない）。`削除` の間は行に「ブランチも削除」の印が出て、チェックを外すと印は消える（扱いは覚えている）。
  func testShiftTabCyclesTheBranchChoiceOnlyWhileChecked() {
    let m = makeModel()
    let caution = m.rows[2]
    m.move(2)
    m.cycleBranchChoice()
    XCTAssertEqual(m.branchChoice(of: caution), .keep, "チェックしていない行には効かない")
    m.toggleAtCursor()
    m.cycleBranchChoice()
    XCTAssertEqual(m.branchChoice(of: caution), .delete)
    XCTAssertTrue(m.showsBranchDeletion(caution))
    m.toggleAtCursor()
    XCTAssertFalse(m.showsBranchDeletion(caution), "実行の対象でない間は出さない")
    m.toggleAtCursor()
    XCTAssertTrue(m.showsBranchDeletion(caution), "付け直すと覚えていた `削除` に戻る")
    m.cycleBranchChoice()
    XCTAssertEqual(m.branchChoice(of: caution), .keep)
  }

  /// 行クリックはカーソルもその行へ移す（次に space/↵ が効く行がハイライトと一致する）。
  func testToggleAtMovesCursor() {
    let m = makeModel()
    m.toggle(at: m.rows[2].id)
    XCTAssertEqual(m.cursor, 2)
    XCTAssertEqual(m.cursorRow?.name, "caution")
  }

  func testCannotExecuteWithNothingSelected() {
    let m = makeModel()
    m.toggleAtCursor()
    m.move(1)
    m.toggleAtCursor()
    XCTAssertEqual(m.selectedCount, 0)
    XCTAssertFalse(m.canExecute)
  }

  /// フッターの削除の予告の内訳は、チェック済み行のうち**ブランチも消える行だけ**を数える——
  /// 選択総数とは別の勘定で、prunable の安全行と `残す` の確認行は選ばれていても入らない。
  func testBranchDeleteCountFollowsCheckAndBranchChoice() {
    let m = makeModel()
    XCTAssertEqual(m.selectedCount, 2)
    XCTAssertEqual(m.branchDeleteCount, 1, "prunable の安全行はブランチに触らない")
    m.toggle(at: m.rows[2].id)
    XCTAssertEqual(m.branchDeleteCount, 1, "確認行の既定 `残す` は数えない")
    m.chooseBranch(.delete)
    XCTAssertEqual(m.branchDeleteCount, 2)
    m.chooseBranch(.keep)
    XCTAssertEqual(m.branchDeleteCount, 1)
    m.toggle(at: m.rows[0].id)
    XCTAssertEqual(m.branchDeleteCount, 0, "チェックを外した行は数えない")
  }

  func testRequestsCarryPerRowBranchDecision() {
    let m = makeModel()
    m.toggle(at: m.rows[2].id)
    m.chooseBranch(.delete)
    XCTAssertEqual(
      m.requests(),
      [
        CleanDeleteRequest(path: "/wt/safe-a", branch: "feat/a", head: "aaa", deleteBranch: true),
        CleanDeleteRequest(path: "/wt/safe-b", branch: "feat/b", head: "bbb", deleteBranch: false),
        CleanDeleteRequest(path: "/wt/caution", branch: "feat/c", head: "ccc", deleteBranch: true),
      ])
  }

  // MARK: - 3 フェーズ

  func testBeginRunEntersDeletingWithOnlySelectedRows() {
    let m = makeModel()
    m.beginRun(m.requests())
    XCTAssertEqual(m.phase, .deleting)
    XCTAssertEqual(m.run?.requests.map(\.path), ["/wt/safe-a", "/wt/safe-b"], "選んだ行だけが並ぶ")
    XCTAssertEqual(m.run?.states, [.pending, .pending])
    XCTAssertEqual(m.totalCount, 2)
    XCTAssertFalse(m.canExecute, "削除中は実行できない")
  }

  func testProgressIsCountedFromStates() {
    let m = makeModel()
    m.beginRun(m.requests())
    m.markRunning(path: "/wt/safe-a")
    XCTAssertEqual(m.run?.states.first, .running)
    m.markFinished(path: "/wt/safe-a", outcome: .succeeded(branch: "feat/a", pruned: false))
    XCTAssertEqual(m.doneCount, 1)
    XCTAssertEqual(m.failedCount, 0)
    XCTAssertEqual(m.phase, .deleting, "待機が残っている間は削除中")
    m.markFinished(
      path: "/wt/safe-b", outcome: .failed(CleanFailure(step: .worktree, log: "fatal: nope")))
    XCTAssertEqual(m.doneCount, 1)
    XCTAssertEqual(m.failedCount, 1)
    XCTAssertEqual(m.phase, .deleting, "削除後の列挙が着地するまでは削除中")
    m.markLanded()
    XCTAssertEqual(m.phase, .failed)
  }

  /// 中断は「まだ撃っていない残り」を止める。実行中が残っている間は据わらず、撃たれないと決まった
  /// 待機はその場で `.skipped` へ落ちる（「まだ撃つものが残っている」と読める状態を残さない）。
  func testCancelSettlesOnceNothingIsRunning() {
    let m = makeModel()
    m.beginRun(m.requests())
    m.markRunning(path: "/wt/safe-a")
    m.cancelRun()
    XCTAssertTrue(m.runToken?.isCancelled == true, "札は実行側の唯一の入力")
    XCTAssertEqual(m.phase, .deleting, "撃った 1 件は完走させる")
    XCTAssertEqual(m.run?.states.last, .skipped, "未実行の待機は終端状態へ落ちる")
    m.markFinished(path: "/wt/safe-a", outcome: .succeeded(branch: nil, pruned: false))
    XCTAssertEqual(m.run?.isSettled, true, "以降を撃たずに終わる")
    XCTAssertEqual(m.failedCount, 0, "失敗が無ければ、呼び手が掃除の選択画面へ戻す")
  }

  /// 再試行は**失敗行だけ**を撃ち直し、成功行は `.done` のまま残る。失敗行は撃たれるまで `.failed` の
  /// まま（理由と生ログを持ったまま）で、実際に撃たれた行を `markRunning` が動かす。
  func testRetryReturnsOnlyFailedRowsAndKeepsSuccesses() {
    let m = makeModel()
    m.beginRun(m.requests())
    m.markFinished(path: "/wt/safe-a", outcome: .succeeded(branch: "feat/a", pruned: false))
    m.markFinished(
      path: "/wt/safe-b", outcome: .failed(CleanFailure(step: .worktree, log: "fatal: nope")))
    m.markLanded()
    let stale = m.runToken

    let retry = m.retryRequests()

    XCTAssertEqual(retry.map(\.path), ["/wt/safe-b"])
    XCTAssertEqual(
      retry.first?.deleteBranch, false, "確定した依頼のまま（何を消すかは選択画面が決めた通り）")
    XCTAssertEqual(m.doneCount, 1, "成功行は消えない")
    XCTAssertFalse(m.runToken === stale, "中断後の再試行が即座に打ち切られないよう札を張り直す")
    m.markRunning(path: "/wt/safe-b")
    XCTAssertEqual(m.phase, .deleting)
  }

  /// 中断で未実行の行を残したまま再試行し、それがまた失敗しても据わる。
  /// **中断の事実を再試行が取り消さない**（取り消すと、二度と撃たれない待機を待って据わらなくなる）。
  func testRetryAfterCancelStillSettles() {
    let m = makeModel()
    m.toggle(at: m.rows[2].id)
    m.beginRun(m.requests())
    m.markRunning(path: "/wt/safe-a")
    m.cancelRun()
    let failure = CleanFailure(step: .dirty, log: "")
    m.markFinished(path: "/wt/safe-a", outcome: .failed(failure))
    m.markLanded()
    XCTAssertEqual(m.phase, .failed, "未実行の行が残っていても据わる")

    let retry = m.retryRequests()
    XCTAssertEqual(retry.map(\.path), ["/wt/safe-a"], "撃ち直すのは失敗行だけ")
    XCTAssertEqual(m.runToken?.isCancelled, false, "中断済みのトークンで撃ち直さない")
    m.markRunning(path: "/wt/safe-a")
    m.markFinished(path: "/wt/safe-a", outcome: .failed(failure))
    m.markLanded()

    XCTAssertEqual(m.phase, .failed, "再び失敗しても削除中に据わらない")
    XCTAssertEqual(m.failureTargetPath, "/wt/safe-a", "対処の導線が生きている")
  }

  /// 再試行の途中で中断すると、**まだ撃っていない失敗行は失敗のまま残る**
  /// （待機へ倒すと、理由も生ログも消えたまま「全件成功」の終端へ落ちる）。
  func testCancelDuringRetryKeepsUnfiredFailures() {
    let m = makeModel()
    m.beginRun(m.requests())
    let failure = CleanFailure(step: .worktree, log: "fatal: nope")
    m.markFinished(path: "/wt/safe-a", outcome: .failed(failure))
    m.markFinished(path: "/wt/safe-b", outcome: .failed(failure))
    m.markLanded()

    _ = m.retryRequests()
    m.markRunning(path: "/wt/safe-a")
    m.cancelRun()
    m.markFinished(path: "/wt/safe-a", outcome: .succeeded(branch: nil, pruned: false))
    m.markLanded()

    XCTAssertEqual(m.failedCount, 1, "撃たれなかった失敗行は消えない")
    XCTAssertEqual(m.run?.states.last, .failed(failure), "理由と生ログもそのまま")
    XCTAssertEqual(m.phase, .failed)
  }

  /// ブランチ削除だけが落ちた行の再試行は、**worktree が既に消えている**ことを依頼へ書き戻す。
  /// 実体の無いパスへ status を撃つと必ず失敗し、「未コミットの変更がある」という逆の理由が出る。
  func testRetryOfBranchFailureSkipsTheWorktreeStep() {
    let m = makeModel()
    m.beginRun(m.requests())
    m.markFinished(
      path: "/wt/safe-a",
      outcome: .failed(CleanFailure(step: .branch, log: "fatal: cannot lock ref")))
    m.markFinished(path: "/wt/safe-b", outcome: .succeeded(branch: nil, pruned: false))
    m.markLanded()

    let retry = m.retryRequests()

    XCTAssertEqual(retry.map(\.path), ["/wt/safe-a"])
    XCTAssertEqual(retry.map(\.worktreeAlreadyRemoved), [true])
    XCTAssertEqual(retry.first?.deleteBranch, true, "残っているのはブランチ削除だけ")
    XCTAssertNil(m.openableFailurePath, "開く先の worktree がもう無い")
  }

  /// 一部失敗画面のカーソルは**失敗行だけ**を巡回する（`o` の対象がそこから決まる）。
  func testFailureCursorWalksFailedRowsOnly() {
    let m = makeModel()
    m.toggle(at: m.rows[2].id)
    m.beginRun(m.requests())
    m.markFinished(path: "/wt/safe-a", outcome: .succeeded(branch: nil, pruned: false))
    let failure = CleanFailure(step: .worktree, log: "fatal: nope")
    m.markFinished(path: "/wt/safe-b", outcome: .failed(failure))
    m.markFinished(path: "/wt/caution", outcome: .failed(failure))
    m.markLanded()

    XCTAssertEqual(m.phase, .failed)
    XCTAssertEqual(m.failureTargetPath, "/wt/safe-b")
    m.move(1)
    XCTAssertEqual(m.failureTargetPath, "/wt/caution")
    m.move(1)
    XCTAssertEqual(m.failureTargetPath, "/wt/safe-b", "端で wrap する")
  }

  func testEndRunReturnsToSelecting() {
    let m = makeModel()
    m.beginRun(m.requests())
    m.endRun()
    XCTAssertEqual(m.phase, .selecting)
    XCTAssertNil(m.run)
  }
}
