import SwiftUI
import XCTest

@testable import Orbe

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

  func testTabCyclesTargetsOnlyWhereWorktreesCanOpenInTabs() {
    for model in [
      DesignSceneFixtures.worktreeCleanModel(),
      DesignSceneFixtures.worktreeCleanRailModel(),
      DesignSceneFixtures.worktreeCleanDeletingModel(),
    ] {
      model.chooseTarget(at: 1)
      let pane = model.activePane
      send(.tab, to: model)
      XCTAssertEqual(model.selectedTargetIndex, 1)
      XCTAssertEqual(model.activePane, pane)
    }

    let failed = DesignSceneFixtures.worktreeCleanFailureModel()
    let list = DesignSceneFixtures.worktreePaletteModel()
    for index in 1...list.targets.count {
      send(.tab, to: failed)
      XCTAssertEqual(WorktreePaletteFieldKeys.handle(KeyInput(.tab), model: list), .handled)
      XCTAssertEqual(failed.selectedTargetIndex, index % failed.targets.count)
      XCTAssertEqual(list.selectedTargetIndex, index % list.targets.count)
    }
  }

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
    XCTAssertEqual(model.clean.cancelState, .accepted)
    send(.escape, to: model)
    XCTAssertEqual(model.clean.cancelState, .accepted)
    XCTAssertEqual(dismissed, 0)
  }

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

  func testEscapeOnRailAndFailedIgnoresRepeatAndDismissesOnFreshPress() {
    let rail = DesignSceneFixtures.worktreeCleanRailModel()
    var railDismissed = 0
    rail.onDismiss = { railDismissed += 1 }
    send(.escape, repeating: true, to: rail)
    XCTAssertEqual(railDismissed, 0, "掃除の左レールでも esc リピートでは閉じない")
    send(.escape, to: rail)
    XCTAssertEqual(railDismissed, 1, "掃除の左レールで押し始め esc は閉じる")

    let failed = DesignSceneFixtures.worktreeCleanFailureModel()
    var failedDismissed = 0
    failed.onDismiss = { failedDismissed += 1 }
    send(.escape, repeating: true, to: failed)
    XCTAssertEqual(failedDismissed, 0, "一部失敗画面でも esc リピートでは閉じない")
    send(.escape, to: failed)
    XCTAssertEqual(failedDismissed, 1, "一部失敗画面で押し始め esc は閉じる")
  }
}
