import XCTest

@testable import Orbe

/// 左レールの `掃除` の契約（選択状態はパレットを開いている間保つ・削除中は切り替えを止める）と、掃除の 3 画面
/// （選択中・削除中・一部失敗）で意味の変わるキーの扱い。`WorktreeCleanModel` の中身は `WorktreeCleanModelTests` で検証する。
@MainActor
extension WorktreePaletteTests {

  /// `掃除` を選ぶと、右ペインに最新の分類で掃除の一覧が出る。掃除の中の ↵ では行を開かない（キーが届く先は
  /// `WorktreePaletteCardKeyTests` が実ウィンドウで検証する）。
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

  /// **分類が未着地でも即座に開く**（着地を待たない）。0 行の間はスケルトンが埋め、件数は出さない。
  func testCleanOpensImmediatelyEvenBeforeClassificationLands() {
    let p = makeModel()
    p.classificationPending = true

    p.selectCategory(.clean)

    XCTAssertEqual(p.mode, .clean, "未着地でも画面は開く")
    XCTAssertTrue(p.clean.rows.isEmpty)
    XCTAssertTrue(p.clean.classificationPending, "0 行の理由（待機中）が画面へ渡る")
    XCTAssertNil(p.cleanCandidateCount)
  }

  /// **分類の着地は、どのカテゴリに居ても掃除へ届く**（選択可否は行ごとの `isReady` が決める）。
  func testClassificationLandingsReachCleanInAnyCategory() {
    let p = makeModel()
    p.classification = []
    XCTAssertTrue(p.clean.rows.isEmpty)

    p.classification = cleanRows()

    XCTAssertEqual(p.mode, .list)
    XCTAssertEqual(p.clean.rows.map(\.name), ["a"], "一覧に居ても届く")
    XCTAssertTrue(p.clean.isChecked(p.clean.rows[0]), "確定した安全行は自動チェックされる")
  }

  /// チェックの状態はパレットを開いている間ずっと保つ——外した安全行は、ほかのカテゴリへ移って戻っても外れた
  /// まま。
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

  /// 左レールを操作している間は、行に作用する操作（チェック・削除）が効かない。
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

  /// 削除中と一部失敗の間は左レールの切り替えを止め、ペインは一覧として扱う。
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

  /// ⌘↵ は、依頼と、中断のトークンを実行側へ渡し、削除中の esc はそのトークンで残りを止める。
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

  /// ↵ は画面ごとに意味が変わる: 選択画面ではチェック、削除中は無反応、一部失敗画面では失敗分の再試行。
  func testConfirmFoldsPerPhase() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    var handed: [[CleanDeleteRequest]] = []
    p.onCleanExecute = { requests, _ in handed.append(requests) }

    p.confirmClean()
    XCTAssertFalse(p.clean.isChecked(p.clean.rows[0]), "選択画面ではチェックを切り替える")

    p.clean.beginRun([
      CleanDeleteRequest(path: "/wt/a", branch: "a", head: "x", deleteBranch: false)
    ])
    p.confirmClean()
    XCTAssertTrue(handed.isEmpty, "削除中の ↵ は無反応")

    p.clean.markFinished(
      path: "/wt/a", outcome: .failed(CleanFailure(step: .worktree, log: "fatal: nope")))
    p.confirmClean()
    XCTAssertTrue(handed.isEmpty, "削除後の列挙が着地するまでの ↵ は再試行しない")
    p.settleCleanRun()
    p.confirmClean()
    XCTAssertEqual(handed.map { $0.map(\.path) }, [["/wt/a"]], "一部失敗画面では失敗分を撃ち直す")
  }

  /// esc も画面ごとに意味が変わる: 削除中は中断、選択画面と一部失敗画面はパレットを閉じる。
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

  /// `o` は一部失敗画面のカーソルが指す失敗行のパスで撃つ（`prepareDirectory` を通らない）。
  func testOpenCleanFailureUsesTheCursorRowPath() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    var opened: [String] = []
    p.onOpenWorktree = { opened.append($0) }

    p.openCleanFailure()
    XCTAssertTrue(opened.isEmpty, "選択画面では効かない")

    p.clean.beginRun([
      CleanDeleteRequest(path: "/wt/a", branch: "a", head: "x", deleteBranch: false)
    ])
    p.clean.markFinished(
      path: "/wt/a", outcome: .failed(CleanFailure(step: .worktree, log: "fatal: nope")))
    p.settleCleanRun()
    p.openCleanFailure()
    XCTAssertEqual(opened, ["/wt/a"])
  }

  /// 行指定の `retryClean(at:)` はその失敗行だけを新しいトークンで実行側へ渡し、非失敗パスや削除中は発火しない。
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

  /// 行指定の `openCleanFailure(at:)` は指定の失敗行へカーソルを移して開く。非失敗パス・不在パスではカーソルを
  /// 動かさず既存のカーソル行も開かない。worktree 削除済みの `.branch` 失敗行や削除中も開かない。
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

  /// 削除後の列挙の着地までは削除中の画面に留まり、**失敗が 1 件も無ければ選択画面へ戻り、掃除に留まる**（中断も
  /// 同じ終端を通る）。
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

  /// 失敗があれば一部失敗画面へ進む（成功行を消さない）。
  func testSettleMovesToFailureScreen() {
    let p = makeModel()
    p.classification = cleanRows()
    p.selectCategory(.clean)
    p.clean.beginRun([
      CleanDeleteRequest(path: "/wt/a", branch: "a", head: "x", deleteBranch: false)
    ])
    p.clean.markFinished(
      path: "/wt/a", outcome: .failed(CleanFailure(step: .worktree, log: "fatal: nope")))

    p.settleCleanRun()

    XCTAssertEqual(p.mode, .clean)
    XCTAssertEqual(p.clean.phase, .failed)
  }

  private func cleanRows() -> [CleanRow] {
    WorktreeCleanClassifier.classify(
      [
        WorktreeCleanFacts(
          path: "/wt/a", branch: "feat/a", head: "aaa", upstream: "origin/feat/a",
          track: .gone, openPR: .none,
          status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
          containment: .patchEquivalent(target: "main"), operation: .none)
      ])
  }
}
