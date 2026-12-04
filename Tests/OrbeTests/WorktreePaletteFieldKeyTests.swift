import SwiftUI
import XCTest

@testable import Orbe

/// worktree パレット（⌘T）の入力欄のキーの入口 `WorktreePaletteFieldKeys.handle` に、キーストローク 1 回分の値を直接渡して、一覧の画面・
/// 左レール・ベースを選ぶ画面のキーが意図した操作になり、入力欄から焦点を逃がさないよう握ることを固定する。
///
/// 壊れると何が起きるか: ⇧⇥ が起動先を回す・⇥ がベースを回す。⇥・⇧⇥ で焦点が入力欄から外へ逃げて、↑↓ と打鍵が効かなくなる。
/// 文字を打っている途中の ← が文字カーソルでなく左レールへ移る、左レールで行が動く、`[` が打てない。ベースを選ぶ画面の esc で
/// ベースが変わる、または一覧へ戻った後に入力欄が一覧のキーを受けない。
@MainActor
final class WorktreePaletteFieldKeyTests: OrbeTestCase {
  /// キー 1 打を入口へ渡し、握る（入力欄へ届けない）ことを確かめる。
  private func send(
    _ key: KeyEquivalent, _ modifiers: EventModifiers = [], to model: WorktreePaletteModel,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(key, modifiers: modifiers), model: model), .handled,
      "握る（入力欄へ届けない）", file: file, line: line)
  }

  /// 作成行の選択中、⇧⇥ はベースだけを回し、⇥ は起動先だけを回す。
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

  /// ベースを選ぶ画面の esc は選ばずに一覧へ戻り、ベースは変わらない。入力欄は一覧のキーを受け直す。
  func testEscapeFromTheBasePickerKeepsTheBaseAndTheFieldStillWorks() {
    let model = DesignSceneFixtures.worktreePaletteBasePickerModel()
    XCTAssertEqual(model.mode, .basePicker, "前提: ベースを選ぶ画面")

    send(.escape, to: model)

    XCTAssertEqual(model.mode, .list)
    XCTAssertEqual(model.selectedBaseChoice?.role, .previous)
    XCTAssertNil(model.pickedBase)
    send(.backtab, .shift, to: model)
    XCTAssertEqual(model.selectedBaseChoice?.role, .defaultBranch, "⇧⇥ が効く")
  }

  /// ベースを選ぶ画面の ⇥・⇧⇥ は何もせずに握る（焦点を入力欄から逃がさない）。
  func testTabAndShiftTabInTheBasePickerKeepTheFocusInTheField() {
    let model = DesignSceneFixtures.worktreePaletteBasePickerModel()
    XCTAssertEqual(model.mode, .basePicker, "前提: ベースを選ぶ画面")

    send(.tab, to: model)
    send(.backtab, .shift, to: model)

    XCTAssertEqual(model.mode, .basePicker, "ベースを選ぶ画面に留まる")
  }

  // MARK: - 左レール

  /// 検索欄が空の `←` で左レールへ移り、`↑↓` がカテゴリを替え（行は動かない）、`→` で一覧へ戻る。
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

  /// 文字を打っている間の `←` `→` は文字カーソルの移動に使う（入力欄へ通す）。
  func testArrowsMoveTheTextCursorWhileTheFieldHasText() {
    let model = DesignSceneFixtures.worktreePaletteFilteredModel()
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(.leftArrow), model: model), .ignored)
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(.rightArrow), model: model), .ignored)
    XCTAssertEqual(model.activePane, .list)
  }

  /// 左レールの間は行に作用する操作が効かない（⇧⇥ でベースが回らない・← で文字カーソルも動かない）。`↵` は
  /// 一覧へ移るだけで、文字は入力欄へ通して一覧へ戻る。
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
    model.submit()
    XCTAssertEqual(executed, 0, "↵ は一覧へ移るだけ")
    XCTAssertEqual(model.activePane, .list)

    model.focusRail()
    XCTAssertEqual(
      WorktreePaletteFieldKeys.handle(KeyInput(KeyEquivalent("a")), model: model), .ignored,
      "文字は入力欄へ通す")
    model.query = "a"
    model.onQueryChanged()
    XCTAssertEqual(model.activePane, .list, "打つと一覧へ戻る")
  }

  /// `⌘[` / `⌘]` はペインに依らず前／次のカテゴリへ。修飾の無い `[` `]` は文字として入力欄へ通す。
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
}
