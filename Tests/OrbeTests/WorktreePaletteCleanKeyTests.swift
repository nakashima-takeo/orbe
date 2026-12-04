import SwiftUI
import XCTest

@testable import Orbe

/// 掃除のキーの入口 `WorktreePaletteCardKeys.handle` に、キーストローク 1 回分の値を直接渡して、3 画面（選択中・削除中・一部失敗）と
/// 左レールでキーが意図した操作になり、どのキーもカードから焦点を逃がさないよう握ることを固定する。
///
/// 壊れると何が起きるか: 押し続けた ⌘↵ のリピートで次の削除が始まる・削除中に左レールや ⇧⇥ が効いて実行の対象が
/// 見えないところで変わる・一部失敗の ↵ のリピートで再試行が重なる・左レールの ↑↓ で行のカーソルが動く。
@MainActor
final class WorktreePaletteCleanKeyTests: OrbeTestCase {
  @discardableResult
  private func send(
    _ key: KeyEquivalent, _ modifiers: EventModifiers = [], repeating: Bool = false,
    to model: WorktreePaletteModel, file: StaticString = #filePath, line: UInt = #line
  ) -> KeyPress.Result {
    let result = WorktreePaletteCardKeys.handle(
      KeyInput(key, modifiers: modifiers, isRepeat: repeating), model: model)
    XCTAssertEqual(result, .handled, "握る（カードから焦点を逃がさない）", file: file, line: line)
    return result
  }

  /// 選択中: space と ↵ でチェック（↵ は押し続けたリピートでは切り替えない）、⇧⇥ でブランチの扱い、⌘↵ で削除
  /// （押し続けたリピートでは始めない）。
  func testSelectingKeys() throws {
    let model = DesignSceneFixtures.worktreeCleanModel()
    var runs = 0
    model.onCleanExecute = { _, _ in runs += 1 }
    let clean = model.clean
    let caution = try XCTUnwrap(
      clean.selectableRows.firstIndex { $0.group == .caution && $0.branch != nil })
    for _ in 0..<caution { send(.downArrow, to: model) }

    send(.space, to: model)
    XCTAssertTrue(clean.isChecked(try XCTUnwrap(clean.cursorRow)))
    send(.backtab, .shift, to: model)
    XCTAssertEqual(clean.branchChoice(of: try XCTUnwrap(clean.cursorRow)), .delete)
    send(.return, to: model)
    XCTAssertFalse(clean.isChecked(try XCTUnwrap(clean.cursorRow)), "↵ もチェックを切り替える")
    send(.return, repeating: true, to: model)
    XCTAssertFalse(clean.isChecked(try XCTUnwrap(clean.cursorRow)), "押し続けたリピートでは切り替えない")

    send(.return, .command, repeating: true, to: model)
    XCTAssertEqual(runs, 0, "リピートでは削除を始めない")
    send(.return, .command, to: model)
    XCTAssertEqual(runs, 1)
  }

  /// 選択中の ← で左レールへ移り、左レールの ↑↓ はカテゴリを替える（行のカーソルは動かない）。`↵` で一覧へ戻る。
  func testLeftArrowMovesToTheRailAndTheRailSwitchesCategories() {
    let model = DesignSceneFixtures.worktreeCleanModel()
    let cursor = model.clean.cursor

    send(.leftArrow, to: model)
    XCTAssertEqual(model.activePane, .rail)
    send(.space, to: model)
    XCTAssertTrue(model.clean.isChecked(model.clean.rows[0]), "左レールの間はチェックしない")
    send(.upArrow, to: model)
    XCTAssertEqual(model.category, .pullRequests)
    XCTAssertEqual(model.mode, .list)

    model.moveCategory(1)
    XCTAssertEqual(model.mode, .clean)
    send(.return, to: model)
    XCTAssertEqual(model.activePane, .list)
    XCTAssertEqual(model.clean.cursor, cursor, "行のカーソルは動いていない")
  }

  /// 削除中は esc（残りを止める）だけが効き、ほかのキーは何もせずに握る。
  func testDeletingAcceptsOnlyEscape() {
    let model = DesignSceneFixtures.worktreeCleanDeletingModel()
    var dismissed = 0
    model.onDismiss = { dismissed += 1 }

    send(.leftArrow, to: model)
    send(KeyEquivalent("]"), .command, to: model)
    send(.space, to: model)
    XCTAssertEqual(model.category, .clean)
    XCTAssertEqual(model.activePane, .list)
    XCTAssertEqual(model.clean.phase, .deleting)

    send(.escape, to: model)
    XCTAssertTrue(model.clean.runToken?.isCancelled == true)
    XCTAssertEqual(dismissed, 0)
  }

  /// 一部失敗: ↵ で失敗分を再試行（押し続けたリピートでは重ねない）、`o` で失敗した worktree を開く。
  func testFailedRetriesAndOpens() {
    let model = DesignSceneFixtures.worktreeCleanFailureModel()
    var retried = 0
    var opened: [String] = []
    model.onCleanExecute = { _, _ in retried += 1 }
    model.onOpenWorktree = { opened.append($0) }
    XCTAssertEqual(model.clean.phase, .failed, "前提: 一部失敗")

    send(KeyEquivalent("o"), to: model)
    XCTAssertEqual(opened.count, 1)

    send(.return, repeating: true, to: model)
    XCTAssertEqual(retried, 0, "リピートでは再試行しない")
    send(.return, to: model)
    XCTAssertEqual(retried, 1)
    XCTAssertEqual(model.clean.phase, .deleting, "再試行は削除中の画面へ戻る")
  }
}
