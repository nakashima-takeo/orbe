import XCTest

@testable import Orbe

@MainActor
extension WorktreePaletteTests {

  func testCleanCategoryShowsTheLatestClassificationWithoutOpeningRows() {
    let p = makeModel()
    p.classification = cleanRows()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }

    p.selectCategory(.clean)

    XCTAssertEqual(p.mode, .clean)
    XCTAssertEqual(p.clean.rows.map(\.name), ["a"], "最新の分類で開く")
    p.submit()
    XCTAssertTrue(executed.isEmpty, "掃除の中の ↵ は onExecute に渡さない")
    XCTAssertEqual(p.cleanCandidateCount, 1, "左レールの件数は安全群の数")
  }

  func testCleanOpensImmediatelyEvenBeforeClassificationLands() {
    let p = makeModel()
    p.classificationPending = true

    p.selectCategory(.clean)

    XCTAssertEqual(p.mode, .clean, "未着地でも画面は開く")
    XCTAssertTrue(p.clean.rows.isEmpty)
    XCTAssertTrue(p.clean.classificationPending, "0 行の理由（待機中）が画面へ渡る")
    XCTAssertNil(p.cleanCandidateCount)
  }

  func testCleanSelectionSurvivesLeavingAndReturning() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    p.confirmClean()
    XCTAssertFalse(p.clean.isChecked(p.clean.rows[0]), "前提: 外した")

    p.selectCategory(.branches)
    p.classification = cleanRows()
    p.selectCategory(.clean)

    XCTAssertFalse(p.clean.isChecked(p.clean.rows[0]), "戻っても外したまま")
  }

  func testRowOperationsDoNothingWhileTheRailIsFocused() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    var handed = 0
    p.onCleanExecute = { _, _ in handed += 1 }

    p.focusRail()
    p.confirmClean()
    p.executeClean()

    XCTAssertTrue(p.clean.isChecked(p.clean.rows[0]))
    XCTAssertEqual(handed, 0)
  }

  func testCategoryIsLockedWhileDeletingOrFailed() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    p.focusRail()
    p.clean.beginRun([
      CleanDeleteRequest(path: "/wt/a", branch: "a", head: "x", deleteBranch: false)
    ])

    XCTAssertTrue(p.isCategoryLocked)
    XCTAssertEqual(p.activePane, .list, "止まった左レールに焦点を残さない")
    p.moveCategory(1)
    p.selectCategory(.all)
    XCTAssertEqual(p.category, .clean, "削除中は切り替わらない")

    p.clean.markFinished(
      path: "/wt/a", outcome: .failed(CleanFailure(step: .worktree, log: "fatal: nope")))
    p.settleCleanRun()
    p.moveCategory(1)
    XCTAssertEqual(p.category, .clean, "一部失敗の間も切り替わらない")
  }

  func testExecuteCleanBeginsRunAndHandsOverTheToken() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    var handed: [(requests: [CleanDeleteRequest], token: CleanRunToken)] = []
    p.onCleanExecute = { handed.append(($0, $1)) }

    p.executeClean()

    XCTAssertEqual(handed.count, 1)
    XCTAssertEqual(handed.first?.requests.map(\.path), ["/wt/a"])
    XCTAssertEqual(p.clean.phase, .deleting)
    p.exitOrCancelClean()
    XCTAssertTrue(handed.first?.token.isCancelled == true, "esc の中断が実行側に届く")
  }

  func testEscapeFoldsPerPhase() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    var dismissed = 0
    p.onDismiss = { dismissed += 1 }
    p.exitOrCancelClean()
    XCTAssertEqual(dismissed, 1, "選択画面の esc は閉じる")

    let requests = [CleanDeleteRequest(path: "/wt/a", branch: "a", head: "x", deleteBranch: false)]
    p.clean.beginRun(requests)
    p.exitOrCancelClean()
    XCTAssertTrue(p.clean.runToken?.isCancelled == true, "削除中の esc は中断")
    XCTAssertEqual(dismissed, 1)

    p.clean.markFinished(
      path: "/wt/a", outcome: .failed(CleanFailure(step: .worktree, log: "fatal: nope")))
    p.settleCleanRun()
    p.exitOrCancelClean()
    XCTAssertEqual(dismissed, 2, "一部失敗画面の esc は閉じる")
  }

  func testRetryCleanAtPathHandsOnlyThatRowToExecutor() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    var handed: [(paths: [String], token: CleanRunToken)] = []
    p.onCleanExecute = { requests, token in handed.append((requests.map(\.path), token)) }
    let failure = CleanFailure(step: .worktree, log: "fatal: nope")
    p.clean.beginRun([
      CleanDeleteRequest(path: "/wt/a", branch: "a", head: "x", deleteBranch: false),
      CleanDeleteRequest(path: "/wt/b", branch: "b", head: "y", deleteBranch: false),
      CleanDeleteRequest(path: "/wt/c", branch: "c", head: "z", deleteBranch: false),
    ])
    p.clean.markFinished(path: "/wt/a", outcome: .failed(failure))
    p.clean.markFinished(path: "/wt/b", outcome: .failed(failure))
    p.clean.markFinished(path: "/wt/c", outcome: .succeeded(branch: nil, pruned: false))
    p.settleCleanRun()
    let staleToken = p.clean.runToken

    p.retryClean(at: "/wt/c")
    p.retryClean(at: "/wt/missing")
    XCTAssertTrue(handed.isEmpty, "成功行・不在パスでは実行しない")
    XCTAssertEqual(p.clean.phase, .failed)

    p.retryClean(at: "/wt/b")
    XCTAssertEqual(handed.map(\.paths), [["/wt/b"]], "クリックした 1 行だけを撃ち直す")
    XCTAssertFalse(handed.first?.token === staleToken)

    p.retryClean(at: "/wt/a")
    XCTAssertEqual(handed.count, 1, "削除中は受け付けない")
  }

  func testOpenCleanFailureAtPathMovesCursorAndIgnoresNonFailures() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    var opened: [String] = []
    p.onOpenWorktree = { opened.append($0) }
    let worktreeFailure = CleanFailure(step: .worktree, log: "fatal: nope")
    let branchFailure = CleanFailure(step: .branch, log: "error: not merged")
    p.clean.beginRun([
      CleanDeleteRequest(path: "/wt/a", branch: "a", head: "x", deleteBranch: false),
      CleanDeleteRequest(path: "/wt/b", branch: "b", head: "y", deleteBranch: false),
      CleanDeleteRequest(path: "/wt/c", branch: "c", head: "z", deleteBranch: true),
      CleanDeleteRequest(path: "/wt/d", branch: "d", head: "w", deleteBranch: false),
    ])
    p.clean.markFinished(path: "/wt/a", outcome: .failed(worktreeFailure))
    p.clean.markFinished(path: "/wt/b", outcome: .failed(worktreeFailure))
    p.clean.markFinished(path: "/wt/c", outcome: .failed(branchFailure))
    p.clean.markFinished(path: "/wt/d", outcome: .succeeded(branch: nil, pruned: false))
    p.settleCleanRun()
    XCTAssertEqual(p.clean.failureTargetPath, "/wt/a", "前提: 先頭失敗行にカーソル")

    p.openCleanFailure(at: "/wt/d")
    p.openCleanFailure(at: "/wt/missing")
    XCTAssertEqual(p.clean.failureTargetPath, "/wt/a", "非失敗パスではカーソルを動かさない")
    XCTAssertTrue(opened.isEmpty, "既存のカーソル行を誤って開かない")

    p.openCleanFailure(at: "/wt/b")
    XCTAssertEqual(p.clean.failureTargetPath, "/wt/b")
    XCTAssertEqual(opened, ["/wt/b"])

    p.openCleanFailure(at: "/wt/c")
    XCTAssertEqual(opened, ["/wt/b"], "worktree が無い .branch 失敗行は開かない")

    p.retryClean(at: "/wt/b")
    p.openCleanFailure(at: "/wt/b")
    XCTAssertEqual(opened, ["/wt/b"], "削除中は開かない")
  }

  func testSettleReturnsToSelectionAndStaysInCleanWhenNothingFailed() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    p.clean.beginRun([
      CleanDeleteRequest(path: "/wt/a", branch: "a", head: "x", deleteBranch: false)
    ])
    p.clean.markFinished(path: "/wt/a", outcome: .succeeded(branch: "a", pruned: false))
    XCTAssertEqual(p.clean.phase, .deleting, "削除後の列挙が着地するまでは削除中")
    XCTAssertTrue(p.isBusy, "着地までは scrim で閉じない")

    p.settleCleanRun()

    XCTAssertEqual(p.mode, .clean)
    XCTAssertEqual(p.clean.phase, .selecting)
    XCTAssertFalse(p.isCategoryLocked, "左レールの切り替えが戻る")
  }

  private func cleanRows() -> [CleanRow] {
    WorktreeCleanClassifier.classify(
      [
        WorktreeCleanFacts(
          path: "/wt/a", branch: "feat/a", head: "aaa", upstream: "origin/feat/a",
          track: .gone, openPR: .none,
          status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
          containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
          unreferencedCommits: 0)
      ])
  }
}
