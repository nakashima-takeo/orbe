import XCTest

@testable import Orbe

/// Issues・PRs の上部フィルターペイン（`.filter`）の遷移・キーボード切替と、ペイン移動時の入力モダリティ復帰。
///
/// 壊れると何が起きるか: 先頭行や 0 件の状態から `↑` でフィルターへ入れず（または 0 件絞り込み後に解除へ戻れず）、
/// フィルター上で `↵` を押すと作成行の答え待ちに吸い込まれて操作不能や誤作成が起きる。キーボードでペインを移した
/// 直後に静止しているカーソルへ選択とペインを奪われる。
@MainActor
extension WorktreePaletteTests {

  /// Issues・PRs の先頭行または 0 件からの `↑` は先頭チップへ移り、左右移動で先頭から左レール・末尾で停止する。
  /// フィルターからのカテゴリ切替は一覧へ戻り、ロック中は一覧として扱う。
  func testUpFromTopOrEmptyEntersFilterAndNavigatesToRail() {
    let issues = DesignSceneFixtures.worktreePaletteIssuesModel()
    issues.move(1)
    XCTAssertEqual(issues.selected, 1, "前提: 2 行目")
    issues.move(-1)
    XCTAssertEqual(issues.selected, 0, "2 行目からの ↑ は先頭行へ戻るだけ")
    XCTAssertEqual(issues.activePane, .list)

    issues.move(-1)
    XCTAssertEqual(issues.activePane, .filter(.assigned))
    XCTAssertEqual(issues.focusedFilter, .assigned)

    issues.moveFilter(1)
    XCTAssertEqual(issues.activePane, .filter(.authored))
    issues.moveFilter(1)
    XCTAssertEqual(issues.activePane, .filter(.authored), "末尾での右移動は停止する")
    issues.moveFilter(-1)
    issues.moveFilter(-1)
    XCTAssertEqual(issues.activePane, .rail, "先頭での左移動は左レールへ移る")
    XCTAssertNil(issues.focusedFilter)

    issues.moveCategory(1)
    XCTAssertEqual(issues.category, .pullRequests)
    XCTAssertEqual(issues.activePane, .rail, "左レールからのカテゴリ切替は左レールを保つ")

    issues.focusFilter(.reviewRequested)
    XCTAssertEqual(issues.activePane, .filter(.reviewRequested))
    issues.moveCategory(-1)
    XCTAssertEqual(issues.category, .issues)
    XCTAssertEqual(issues.activePane, .list, "フィルターからのカテゴリ切替は一覧へ戻る")

    issues.focusFilter(.assigned)
    issues.isPreparing = true
    XCTAssertEqual(issues.activePane, .list, "ロック中はフィルターに焦点を残さない")
    XCTAssertNil(issues.focusedFilter)

    let emptyPRs = DesignSceneFixtures.worktreePaletteGitHubEmptyModel()
    XCTAssertTrue(emptyPRs.items.isEmpty, "前提: open な PR が 0 件")
    emptyPRs.move(-1)
    XCTAssertEqual(emptyPRs.activePane, .filter(.reviewRequested), "0 件でも ↑ で先頭チップへ入れる")
  }

  /// キーボードによるチップ切替はフィルターに留まって実行を走らせず、作成行の名前確認待ち中でも保留に入らない。
  /// クリック相当の `toggleFilter` は一覧へ戻る。
  func testKeyboardFilterToggleStaysFocusedEvenWhileCreateRowIsUndecided() {
    let p = DesignSceneFixtures.worktreePaletteIssuesModel()
    var executed = 0
    p.onExecute = { _, _ in executed += 1 }
    p.move(1)
    XCTAssertEqual(p.selected, 1, "前提: 2 行目を選んでいる")

    p.focusFilter(.assigned)
    p.toggleFocusedFilter()
    XCTAssertEqual(p.labels, ["#221", "#219"])
    XCTAssertEqual(p.activePane, .filter(.assigned), "キーボード切替後はフィルターに留まる")
    XCTAssertEqual(p.selected, 0, "一覧の選択は入力の規則へ戻る")

    // 一致する Issue が無く有効性の答え待ち（isSettled == false）の状態で ↵（activate）を撃つ。
    p.query = "zznew"
    p.onQueryChanged()
    XCTAssertFalse(p.isSettled, "前提: 作成行の有効性が未回答")
    p.move(-1)
    XCTAssertEqual(p.activePane, .filter(.assigned), "前提: 0 件からフィルターへ入る")
    p.activate()
    XCTAssertFalse(p.hasPendingActivation, "フィルター上の ↵ は保留に吸い込まれない")
    XCTAssertEqual(executed, 0, "フィルター上の ↵ は起動しない")
    XCTAssertEqual(p.activePane, .filter(.assigned))
    XCTAssertTrue(p.issueFilters.isEmpty, "指していたチップが即座にオフになる")

    p.toggleFilter(.authored)
    XCTAssertEqual(p.issueFilters, [.authored])
    XCTAssertEqual(p.activePane, .list, "クリック相当の切替は一覧へ戻る")
  }

  /// ペイン移動（一覧先頭の ↑・左レール・一覧復帰）は入力モダリティを keyboard へ戻し、静止カーソルの `hoverSelect` に
  /// ペインも選択も奪われない。
  func testPaneMovesRestoreKeyboardModalityAgainstHover() {
    let p = DesignSceneFixtures.worktreePaletteIssuesModel()
    p.inputModality = .pointer
    p.hoverSelect(1)
    XCTAssertEqual(p.selected, 1, "前提: pointer のままなら hoverSelect が効く")
    p.move(-1)
    XCTAssertEqual(p.selected, 0)

    p.inputModality = .pointer
    p.move(-1)
    XCTAssertEqual(p.activePane, .filter(.assigned), "前提: フィルターへ移る")
    p.hoverSelect(1)
    XCTAssertEqual(p.activePane, .filter(.assigned), "フィルター移動後は hoverSelect に戻されない")
    XCTAssertEqual(p.selected, 0)

    p.inputModality = .pointer
    p.focusRail()
    p.hoverSelect(1)
    XCTAssertEqual(p.activePane, .rail, "左レール移動後は hoverSelect に戻されない")
    XCTAssertEqual(p.selected, 0)

    p.inputModality = .pointer
    p.focusList()
    p.hoverSelect(1)
    XCTAssertEqual(p.selected, 0, "一覧復帰直後も hoverSelect に選択を奪われない")
  }
}
