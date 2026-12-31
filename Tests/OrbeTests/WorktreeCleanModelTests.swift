import XCTest

@testable import Orbe

@MainActor
final class WorktreeCleanModelTests: OrbeTestCase {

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
          operation: .none, submoduleCommits: 0, unreferencedCommits: 0),
        WorktreeCleanFacts(
          path: "/wt/safe-b", branch: "feat/b", head: "bbb", isPrunable: true, track: .gone,
          openPR: .none, containment: .patchEquivalent(target: "main"), operation: .none,
          submoduleCommits: 0,
          unreferencedCommits: 0),
        WorktreeCleanFacts(
          path: "/wt/caution", branch: "feat/c", head: "ccc", track: .gone,
          openPR: .none, status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
          containment: .unmerged(count: 6),
          operation: .none, submoduleCommits: 0, unreferencedCommits: 0),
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

  func testDetachedRowHasNoBranchChoice() {
    let m = WorktreeCleanModel()
    m.apply(
      rows: WorktreeCleanClassifier.classify(
        [
          WorktreeCleanFacts(
            path: "/wt/detached", head: "eee",
            openPR: .none, status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
            containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
            unreferencedCommits: 0)
        ]))
    m.toggleAtCursor()
    XCTAssertTrue(m.isChecked(m.rows[0]))
    XCTAssertFalse(m.canChooseBranch(m.rows[0]))
  }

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
        CleanDeleteRequest(
          path: "/wt/safe-a", branch: "feat/a", head: "aaa", submoduleCommits: 0,
          unreferencedCommits: 0, deleteBranch: true
        ),
        CleanDeleteRequest(
          path: "/wt/safe-b", branch: "feat/b", head: "bbb", submoduleCommits: 0,
          unreferencedCommits: 0, deleteBranch: false),
        CleanDeleteRequest(
          path: "/wt/caution", branch: "feat/c", head: "ccc", submoduleCommits: 0,
          unreferencedCommits: 0,
          deleteBranch: true),
      ])
  }

  func testAWorktreeInsideAnotherIsDeletedFirst() {
    let m = WorktreeCleanModel()
    func facts(_ path: String, _ inner: Set<String> = []) -> WorktreeCleanFacts {
      WorktreeCleanFacts(path: path, openPR: .none, innerWorktrees: inner)
    }
    m.apply(
      rows: WorktreeCleanClassifier.classify([
        facts("/a", ["/a/b", "/a/b/c", "/a/d"]), facts("/x"), facts("/a/b", ["/a/b/c"]),
        facts("/a/b/c"), facts("/a/d"),
      ]))
    for path in ["/a", "/x", "/a/b", "/a/b/c"] { m.toggle(at: path) }
    let requests = m.requests()
    XCTAssertEqual(requests.map(\.path), ["/a/b/c", "/a/b", "/a", "/x"])
    XCTAssertEqual(requests.map(\.innerWorktrees), [[], [], ["/a/d"], []])
  }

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
}
