import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class WorktreePaletteFieldKeyTests: OrbeTestCase {
  private func send(
    _ key: KeyEquivalent, _ modifiers: EventModifiers = [], to model: WorktreePaletteModel,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(key, modifiers: modifiers), model: model), .handled,
      "握る（入力欄へ届けない）", file: file, line: line)
  }

  private func sendEscape(
    repeating: Bool = false, to model: WorktreePaletteModel,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let input = KeyInput(.escape, isRepeat: repeating)
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(input, model: model), .ignored,
      "入力欄側は esc を握らずカード側へ通す", file: file, line: line)
    XCTAssertEqual(
      WorktreePaletteCardKeys.handle(input, model: model), .handled,
      "カード側で esc を握る", file: file, line: line)
  }

  func testShiftTabCyclesTheBaseAndTabCyclesTheTarget() {
    let model = DesignSceneFixtures.worktreePaletteNewBranchModel()
    XCTAssertEqual(model.selectedBaseChoice?.role, .previous, "前提: 作成行・初めは前回")

    send(.backtab, .shift, to: model)
    XCTAssertEqual(model.selectedBaseChoice?.role, .defaultBranch, "⇧⇥ でベースが進む")
    XCTAssertEqual(model.selectedTargetName, "claude", "⇧⇥ は起動先を動かさない")

    send(.tab, to: model)
    XCTAssertEqual(model.selectedTargetName, "codex", "⇥ で起動先が進む")
    XCTAssertEqual(model.selectedBaseChoice?.role, .defaultBranch, "⇥ はベースを動かさない")

    send(.backtab, .shift, to: model)
    XCTAssertEqual(model.selectedBaseChoice?.role, .current, "焦点は入力欄に残り、続けて効く")
  }

  func testEscapeRespectsLockAndIgnoresRepeatAcrossListPanes() {
    let model = DesignSceneFixtures.worktreePaletteModel()
    var dismissed = 0
    model.onDismiss = { dismissed += 1 }

    model.isPreparing = true
    sendEscape(to: model)
    XCTAssertEqual(dismissed, 0, "作成中は esc で閉じない")

    model.isPreparing = false
    sendEscape(repeating: true, to: model)
    XCTAssertEqual(dismissed, 0, "ロック解除直後の esc リピートでは閉じない")

    model.pendingActivation = .selection
    sendEscape(to: model)
    XCTAssertEqual(dismissed, 0, "預かり中も esc で閉じない")

    model.pendingActivation = nil
    model.focusRail()
    sendEscape(repeating: true, to: model)
    XCTAssertEqual(dismissed, 0, "左レールでも esc リピートでは閉じない")

    sendEscape(to: model)
    XCTAssertEqual(dismissed, 1, "左レールでの押し始め esc で閉じる")
  }

  func testTabAndShiftTabInTheBasePickerKeepTheFocusInTheField() {
    let model = DesignSceneFixtures.worktreePaletteBasePickerModel()
    XCTAssertEqual(model.mode, .basePicker, "前提: ベースを選ぶ画面")

    send(.tab, to: model)
    send(.backtab, .shift, to: model)

    XCTAssertEqual(model.mode, .basePicker, "ベースを選ぶ画面に留まる")
  }

  func testLeftArrowOnAnEmptyFieldMovesToTheRail() {
    let model = DesignSceneFixtures.worktreePaletteModel()

    send(.leftArrow, to: model)
    XCTAssertEqual(model.activePane, .rail)
    send(.downArrow, to: model)
    XCTAssertEqual(model.category, .branches)
    XCTAssertEqual(model.selected, 0, "左レールの ↑↓ は行を動かさない")
    send(.upArrow, to: model)
    send(.upArrow, to: model)
    XCTAssertEqual(model.category, .clean, "端で回る")

    XCTAssertEqual(
      WorktreePaletteCardKeys.handle(KeyInput(.rightArrow), model: model), .handled,
      "掃除ではカードが受ける")
    XCTAssertEqual(model.activePane, .list)
  }

  func testArrowsMoveTheTextCursorWhileTheFieldHasText() {
    let model = DesignSceneFixtures.worktreePaletteFilteredModel()
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(.leftArrow), model: model), .ignored)
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(.rightArrow), model: model), .ignored)
    XCTAssertEqual(model.activePane, .list)
  }

  func testTheRailIgnoresRowOperations() {
    let model = DesignSceneFixtures.worktreePaletteModel()
    var executed = 0
    model.onExecute = { _, _ in executed += 1 }
    model.move(1)
    XCTAssertTrue(model.isCreateRowSelected, "前提: クイック作成の行")
    model.focusRail()

    send(.backtab, .shift, to: model)
    send(.leftArrow, to: model)
    XCTAssertEqual(model.selectedBaseChoice?.role, .previous, "ベースは回らない")
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(.return, isRepeat: true), model: model), .handled)
    XCTAssertEqual(model.activePane, .rail, "左レールの ↵ リピートでは一覧へ戻らない")
    send(.return, to: model)
    XCTAssertEqual(executed, 0, "↵ は一覧へ移るだけ（onSubmit へ流さない）")
    XCTAssertEqual(model.activePane, .list)

    model.focusRail()
    model.submit()
    XCTAssertEqual(executed, 0, "onSubmit 経由でも選択行を実行しない")
    XCTAssertEqual(model.activePane, .list, "onSubmit 経由でも一覧へ移る")

    model.focusRail()
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(KeyEquivalent("a")), model: model), .ignored,
      "文字は入力欄へ通す")
    model.query = "a"
    model.onQueryChanged()
    XCTAssertEqual(model.activePane, .list, "打つと一覧へ戻る")
  }

  func testCommandBracketsSwitchTheCategory() {
    let model = DesignSceneFixtures.worktreePaletteModel()
    send(KeyEquivalent("]"), .command, to: model)
    XCTAssertEqual(model.category, .branches)
    send(KeyEquivalent("["), .command, to: model)
    send(KeyEquivalent("["), .command, to: model)
    XCTAssertEqual(model.category, .clean, "端で回る")
    XCTAssertEqual(model.mode, .clean)

    let typing = DesignSceneFixtures.worktreePaletteModel()
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(KeyEquivalent("[")), model: typing), .ignored)
    XCTAssertEqual(typing.category, .all)
  }

  func testFilterKeysMoveToggleAndReturnToListEvenWithQuery() {
    let model = DesignSceneFixtures.worktreePaletteIssuesModel()
    model.query = "2"
    model.onQueryChanged()
    XCTAssertGreaterThan(model.items.count, 1, "前提: 複数件が一致する非空クエリ")

    send(.upArrow, to: model)
    XCTAssertEqual(model.activePane, .filter(.assigned))

    send(.rightArrow, to: model)
    XCTAssertEqual(model.activePane, .filter(.authored), "文字があってもチップが動く")
    send(.rightArrow, to: model)
    XCTAssertEqual(model.activePane, .filter(.authored), "末尾では停止")
    send(.upArrow, to: model)
    XCTAssertEqual(model.activePane, .filter(.authored), "↑ は末尾行へ回り込まず停止")

    send(.space, to: model)
    XCTAssertEqual(model.issueFilters, [.authored], "Space でチップがオンになる")
    XCTAssertEqual(model.activePane, .filter(.authored), "切替後もフィルターに留まる")
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(.space, isRepeat: true), model: model), .handled)
    XCTAssertEqual(model.issueFilters, [.authored], "Space のリピートは再切替しない")

    send(.leftArrow, to: model)
    send(.leftArrow, to: model)
    XCTAssertEqual(model.activePane, .rail, "先頭からの ← で左レールへ移る")

    model.focusFilter(.assigned)
    send(.downArrow, to: model)
    XCTAssertEqual(model.activePane, .list)
    XCTAssertEqual(model.selected, 0)

    model.focusFilter(.assigned)
    send(.downArrow, .command, to: model)
    XCTAssertEqual(model.activePane, .list)
    XCTAssertEqual(model.selected, model.items.count - 1, "⌘↓ は一覧の末尾行へ移る")

    model.focusFilter(.assigned)
    send(KeyEquivalent("]"), .command, to: model)
    XCTAssertEqual(model.category, .pullRequests)
    XCTAssertEqual(model.activePane, .list, "⌘] でカテゴリを替えると一覧へ戻る")
  }

  func testFilterKeysConsumeBlockedKeysAndPassThroughTextAndModifiedSpace() {
    let model = DesignSceneFixtures.worktreePaletteIssuesFilterFocusModel()
    var dismissed = 0
    model.onDismiss = { dismissed += 1 }
    let firstTarget = model.selectedTargetName

    send(.leftArrow, .shift, to: model)
    send(.rightArrow, .option, to: model)
    send(.leftArrow, .command, to: model)
    send(.downArrow, .option, to: model)
    send(.return, .command, to: model)
    send(.backtab, .shift, to: model)
    send(KeyEquivalent("i"), .command, to: model)

    XCTAssertEqual(model.activePane, .filter(.assigned), "修飾付き矢印・↵・⇧⇥・⌘I では動かない")
    XCTAssertTrue(model.issueFilters.isEmpty)
    XCTAssertTrue(model.passesFirstInput, "フィルター中の ⌘I は効かない")

    send(.tab, to: model)
    XCTAssertNotEqual(model.selectedTargetName, firstTarget, "⇥ で起動先が巡回する")
    XCTAssertEqual(model.activePane, .filter(.assigned), "⇥ ではフィルターに留まる")

    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(.return, isRepeat: true), model: model), .handled)
    XCTAssertTrue(model.issueFilters.isEmpty, "↵ のリピートはチップを切り替えない")
    send(.return, to: model)
    XCTAssertEqual(model.issueFilters, [.assigned], "無修飾 ↵ は onSubmit へ流さず直接切り替える")
    XCTAssertEqual(model.activePane, .filter(.assigned), "切替後もフィルターに留まる")
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(.space, modifiers: .command), model: model),
      .ignored, "修飾付き Space はシステムショートカットを妨げない")
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(KeyEquivalent("a")), model: model), .ignored,
      "通常文字は入力欄へ通す")

    sendEscape(repeating: true, to: model)
    XCTAssertEqual(dismissed, 0, "絞り込みの札でも esc のリピートでは閉じない")
    sendEscape(to: model)
    XCTAssertEqual(dismissed, 1)
  }
}
