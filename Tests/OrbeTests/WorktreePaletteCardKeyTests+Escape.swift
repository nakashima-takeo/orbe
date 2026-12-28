import AppKit
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
private final class EscapeLeakProbeWindow: OrbeWindow {
  var leakedEscapes = 0

  override func cancelOperation(_ sender: Any?) {
    leakedEscapes += 1
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 { leakedEscapes += 1 }
    super.keyDown(with: event)
  }
}

@MainActor
extension WorktreePaletteCardKeyTests {
  private func mountEscapeProbe(
    _ model: WorktreePaletteModel, awaitsField: Bool = true
  ) -> EscapeLeakProbeWindow {
    let window = EscapeLeakProbeWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: NSSize(width: 800, height: 580)),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = NSHostingView(
      rootView: WorktreePaletteCard(model: model, maxHeight: 580).frame(width: 768))
    holdUntilTestEnds(window)
    flush(window)
    if awaitsField { awaitFieldFocus(window) }
    return window
  }

  private func sendEscape(repeating: Bool = false, to window: NSWindow) {
    send(53, "\u{1B}", repeating: repeating, to: window)
  }

  func testEscapeHoldInBasePickerReturnsToListWithoutDismissing() {
    let model = DesignSceneFixtures.worktreePaletteBasePickerModel()
    var dismissed = 0
    model.onDismiss = { dismissed += 1 }
    let window = mountEscapeProbe(model)
    XCTAssertEqual(model.mode, .basePicker, "前提: ベースを選ぶ画面")
    XCTAssertEqual(model.query, "feat/base-picker")
    let selectedAction = model.selectedItem?.action

    sendEscape(repeating: true, to: window)
    XCTAssertEqual(model.mode, .basePicker, "ベース選択画面の esc リピート単体では戻らない")
    XCTAssertEqual(dismissed, 0)
    XCTAssertEqual(window.leakedEscapes, 0, "esc リピートは応答連鎖へ漏れない")

    sendEscape(to: window)
    XCTAssertEqual(model.mode, .list)
    XCTAssertEqual(model.query, "feat/base-picker", "検索語を保つ")
    XCTAssertEqual(model.selectedItem?.action, selectedAction, "選択位置を保つ")
    XCTAssertEqual(model.selectedBaseChoice?.role, .previous, "ベース選択を変えない")
    XCTAssertNil(model.pickedBase)
    XCTAssertEqual(dismissed, 0)

    sendEscape(repeating: true, to: window)
    sendEscape(repeating: true, to: window)
    XCTAssertEqual(model.mode, .list, "一覧へ戻った後の esc リピートで閉じない")
    XCTAssertEqual(model.query, "feat/base-picker")
    XCTAssertEqual(model.selectedItem?.action, selectedAction)
    XCTAssertEqual(dismissed, 0)
    XCTAssertEqual(window.leakedEscapes, 0, "戻った後の esc リピートも応答連鎖へ漏れない")

    send(48, "\u{19}", [.shift], to: window)
    XCTAssertEqual(model.selectedBaseChoice?.role, .defaultBranch, "戻った後も入力欄が ⇧⇥ を受ける")

    sendEscape(to: window)
    XCTAssertEqual(dismissed, 1, "押し直した esc で閉じる")
    XCTAssertEqual(window.leakedEscapes, 0)
  }

  func testEscapeHoldInRefreshReturnsToListWithoutDismissing() {
    let model = DesignSceneFixtures.worktreePaletteModel(from: .staleSample)
    var dismissed = 0
    model.onDismiss = { dismissed += 1 }
    let window = mountEscapeProbe(model)
    model.query = "release"
    model.onQueryChanged()
    DesignSceneFixtures.enterStaleBranch(model)
    flush(window)
    XCTAssertEqual(model.mode, .refresh, "前提: 最新化の確認画面")

    sendEscape(repeating: true, to: window)
    XCTAssertEqual(model.mode, .refresh, "最新化確認の esc リピート単体では戻らない")
    XCTAssertEqual(dismissed, 0)
    XCTAssertEqual(window.leakedEscapes, 0, "カード側の esc リピートは応答連鎖へ漏れない")

    sendEscape(to: window)
    XCTAssertEqual(model.mode, .list)
    XCTAssertNil(model.refresh)
    XCTAssertEqual(model.query, "release", "検索語を保つ")
    XCTAssertEqual(model.selectedItem?.label, "release/0.9", "選択位置を保つ")
    XCTAssertEqual(dismissed, 0)
    awaitFieldFocus(window)

    sendEscape(repeating: true, to: window)
    sendEscape(repeating: true, to: window)
    XCTAssertEqual(model.mode, .list, "一覧へ戻った後の esc リピートで閉じない")
    XCTAssertEqual(model.query, "release")
    XCTAssertEqual(model.selectedItem?.label, "release/0.9")
    XCTAssertEqual(dismissed, 0)
    XCTAssertEqual(window.leakedEscapes, 0, "入力欄へ戻った後の esc リピートも応答連鎖へ漏れない")

    sendEscape(to: window)
    XCTAssertEqual(dismissed, 1, "押し直した esc で閉じる")
    XCTAssertEqual(window.leakedEscapes, 0)
  }

  func testEscapeHoldDuringCleanDeletionCancelsWithoutDismissingAfterSettle() throws {
    let model = DesignSceneFixtures.worktreeCleanDeletingModel()
    var dismissed = 0
    model.onDismiss = { dismissed += 1 }
    let window = mountEscapeProbe(model, awaitsField: false)
    XCTAssertEqual(model.mode, .clean)
    XCTAssertEqual(model.clean.phase, .deleting, "前提: 掃除の削除中")

    sendEscape(repeating: true, to: window)
    XCTAssertEqual(model.clean.runToken?.isCancelled, false, "削除中の esc リピート単体では中断されない")
    XCTAssertEqual(dismissed, 0)
    XCTAssertEqual(window.leakedEscapes, 0)

    sendEscape(to: window)
    XCTAssertEqual(model.clean.runToken?.isCancelled, true, "押し始め esc で残りの削除を止める")
    XCTAssertEqual(dismissed, 0)

    let running = try XCTUnwrap(model.clean.run?.requests[2].path)
    model.clean.markFinished(path: running, outcome: .succeeded(branch: nil, pruned: false))
    model.settleCleanRun()
    flush(window)
    XCTAssertEqual(model.clean.phase, .selecting, "前提: 削除が着地して選択画面へ戻った")

    sendEscape(repeating: true, to: window)
    sendEscape(repeating: true, to: window)
    XCTAssertEqual(model.mode, .clean)
    XCTAssertEqual(model.clean.phase, .selecting, "着地後の esc リピートで閉じない")
    XCTAssertEqual(dismissed, 0)
    XCTAssertEqual(window.leakedEscapes, 0, "掃除画面の esc リピートは応答連鎖へ漏れない")

    sendEscape(to: window)
    XCTAssertEqual(dismissed, 1, "押し直した esc で閉じる")
    XCTAssertEqual(window.leakedEscapes, 0)
  }

  func testEscapeDuringLastDeletionAndWhileAwaitingRefreshIsConsumed() throws {
    let model = DesignSceneFixtures.worktreeCleanModel()
    let request = try XCTUnwrap(model.clean.requests().first)
    let token = model.clean.beginRun([request])
    model.clean.markRunning(path: request.path)
    var dismissed = 0
    model.onDismiss = { dismissed += 1 }
    let window = mountEscapeProbe(model, awaitsField: false)

    sendEscape(to: window)
    XCTAssertEqual(model.clean.cancelState, .unavailable)
    XCTAssertFalse(token.isCancelled)
    model.clean.markFinished(path: request.path, outcome: .succeeded(branch: nil, pruned: false))
    sendEscape(to: window)
    XCTAssertEqual(model.clean.phase, .deleting)
    XCTAssertEqual(model.clean.cancelState, .unavailable)
    XCTAssertFalse(token.isCancelled)
    XCTAssertEqual(dismissed, 0)
    XCTAssertEqual(window.leakedEscapes, 0)
  }
}
