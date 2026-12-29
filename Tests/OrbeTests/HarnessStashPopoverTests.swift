import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class HarnessStashPopoverTests: PaletteCardWindowTestCase {
  private let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
  private let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
  private let right = String(UnicodeScalar(NSEvent.SpecialKey.rightArrow.rawValue)!)

  private func makePopover(
    _ texts: [String], onSend: @escaping (String) -> Void = { _ in }
  ) -> HarnessStashPopoverModel {
    let items = texts.enumerated().map {
      HarnessStashItem(seq: texts.count - $0.offset, text: $0.element)
    }
    var actions = HarnessStreamActions()
    actions.onSubmitFreshFirstInput = { input in
      onSend(input.text)
      return false
    }
    return HarnessStashPopoverModel(
      workspaceId: UUID(), tabId: 1,
      stream: DesignSceneFixtures.harnessDraftModel(stashItems: items, actions: actions))
  }

  private func texts(_ popover: HarnessStashPopoverModel) -> [String] {
    popover.items.map(\.text)
  }

  func testSelectionCyclesThroughAddRowAndKeepsPositionAfterRemoval() {
    let popover = makePopover(["三", "二", "一"])
    XCTAssertEqual(popover.selectedRow, .item(seq: 3), "開いたときは先頭")
    popover.move(-1)
    XCTAssertEqual(popover.selectedRow, .add)
    popover.move(1)
    XCTAssertEqual(popover.selectedRow, .item(seq: 3))
    popover.jump(1)
    XCTAssertEqual(popover.selectedRow, .add)

    popover.move(-1)
    popover.move(-1)
    XCTAssertEqual(popover.selectedRow, .item(seq: 2))
    popover.remove(seq: 2)
    XCTAssertEqual(popover.selectedRow, .item(seq: 1), "同じ位置へ繰り上がった行")
    popover.remove(seq: 1)
    XCTAssertEqual(popover.selectedRow, .add)
    popover.remove(seq: 3)
    XCTAssertEqual(popover.selectedRow, .add)
    XCTAssertEqual(makePopover([]).selectedRow, .add, "0 件なら追加の行")
  }

  func testEditingIsSavedExceptOnCancel() {
    let popover = makePopover(["二", "一"])
    popover.beginEditing(.item(seq: 2))
    popover.editedText = "捨てる"
    popover.cancelEditing()
    XCTAssertEqual(texts(popover), ["二", "一"])
    XCTAssertNil(popover.editedRow)

    popover.beginEditing(.item(seq: 2))
    popover.editedText = "二の改稿"
    popover.beginEditing(.item(seq: 1))
    XCTAssertEqual(texts(popover), ["二の改稿", "一"], "別のカードへ移ると保存する")
    XCTAssertEqual(popover.editedText, "一")
    popover.editedText = " \n"
    popover.handleStashKey()
    XCTAssertEqual(texts(popover), ["二の改稿", "一"])
    XCTAssertNil(popover.editedRow)

    popover.beginEditing(.add)
    popover.editedText = "三"
    popover.commitEditing()
    XCTAssertEqual(texts(popover), ["三", "二の改稿", "一"])
    XCTAssertEqual(popover.selectedRow, .item(seq: 3), "加えた項目を選ぶ")
    popover.beginEditing(.add)
    popover.commitEditing()
    XCTAssertEqual(popover.items.count, 3)
  }

  func testSubmittingEditSavesItemBeforeSending() {
    var sent: [String] = []
    let popover = makePopover(["一"], onSend: { sent.append($0) })
    popover.beginEditing(.item(seq: 1))
    popover.editedText = "  "
    popover.submitEditing()
    XCTAssertEqual(sent, [])

    popover.editedText = "一の改稿"
    popover.submitEditing()
    XCTAssertEqual(sent, ["一の改稿"])
    XCTAssertEqual(texts(popover), ["一の改稿"])
  }

  func testKeysReachEditorWhileEditingAndReturnToListAfterward() throws {
    var sent: [String] = []
    let popover = makePopover(["二", "一"], onSend: { sent.append($0) })
    var dismissed = 0
    popover.onDismiss = { dismissed += 1 }
    let window = host(
      NSHostingView(
        rootView: HarnessStashPopoverCard(model: popover, maxHeight: 480)
          .frame(width: 452)
          .environment(\.localization, LocalizationStore(language: .ja))),
      size: NSSize(width: 480, height: 500))
    popover.focus()
    flush(window)

    send(125, down, to: window)
    XCTAssertEqual(popover.selectedRow, .item(seq: 1))
    send(124, right, to: window)
    XCTAssertEqual(popover.editedRow, .item(seq: 1))
    pumpMain(until: { window.firstResponder is MessageTextView }, "編集欄にフォーカスが入る")
    let editor = try XCTUnwrap(window.firstResponder as? MessageTextView)

    send(36, "\r", to: window)
    send(0, "a", to: window)
    XCTAssertEqual(popover.editedText, "一\na", "Enter は改行")
    send(126, up, to: window)
    XCTAssertEqual(popover.selectedRow, .item(seq: 1))
    XCTAssertLessThan(editor.selectedRange().location, 2, "↑ は文中のカーソルを動かす")
    XCTAssertEqual(dismissed, 0)

    send(53, "\u{1B}", to: window)
    XCTAssertNil(popover.editedRow, "Esc は一覧へ戻るだけ")
    XCTAssertEqual(dismissed, 0)
    XCTAssertEqual(texts(popover), ["二", "一"])
    XCTAssertEqual(sent, [], "編集欄のキーでは送らない")
    pumpMain(until: { !(window.firstResponder is MessageTextView) }, "編集欄からフォーカスが外れる")
    send(125, down, to: window)
    XCTAssertEqual(popover.selectedRow, .add, "一覧のキーへ戻る")

    send(36, "\r", to: window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "追加欄にフォーカスが入る")
    send(0, "a", to: window)
    send(36, "\r", .command, to: window)
    XCTAssertEqual(texts(popover), ["a", "二", "一"], "⌘↵ は追加")
    XCTAssertNil(popover.editedRow)
    pumpMain(until: { !(window.firstResponder is MessageTextView) }, "追加欄からフォーカスが外れる")
    send(53, "\u{1B}", to: window)
    XCTAssertEqual(dismissed, 1, "一覧の Esc は閉じる")
    send(36, "\r", to: window)
    XCTAssertEqual(sent, ["a"], "一覧の Enter は選択中の項目を送る")
  }

  func testCommandReturnSubmitsEditingWithCapsLockOn() {
    var sent: [String] = []
    let popover = makePopover(["一"], onSend: { sent.append($0) })
    let window = host(
      NSHostingView(
        rootView: HarnessStashPopoverCard(model: popover, maxHeight: 480)
          .frame(width: 452)
          .environment(\.localization, LocalizationStore(language: .ja))),
      size: NSSize(width: 480, height: 500))
    popover.beginEditing(.item(seq: 1))
    flush(window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "編集欄にフォーカスが入る")
    popover.editedText = "一の改稿"
    flush(window)

    send(36, "\r", [.command, .capsLock], to: window)
    XCTAssertEqual(sent, ["一の改稿"])
  }

  func testCardStaysWithinMaxHeightWhileAddingLongText() {
    let limit = Theme.Layout.harnessPopoverStashMinHeight
    let popover = makePopover(["二", "一"])
    popover.beginEditing(.add)
    popover.editedText = Array(repeating: "行", count: 30).joined(separator: "\n")
    let hosting = NSHostingView(
      rootView: HarnessStashPopoverCard(model: popover, maxHeight: limit)
        .frame(width: 452)
        .environment(\.localization, LocalizationStore(language: .ja)))
    _ = host(hosting, size: NSSize(width: 480, height: 500))
    pumpMain(until: { abs(hosting.fittingSize.height - limit) < 1 }, "最大の高さで止まる")
  }

  func testCommitConfirmsMarkedText() throws {
    let popover = makePopover(["一"])
    let window = host(
      NSHostingView(
        rootView: HarnessStashPopoverCard(model: popover, maxHeight: 480)
          .frame(width: 452)
          .environment(\.localization, LocalizationStore(language: .ja))),
      size: NSSize(width: 480, height: 500))
    popover.beginEditing(.item(seq: 1))
    flush(window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "編集欄にフォーカスが入る")
    let editor = try XCTUnwrap(window.firstResponder as? MessageTextView)
    editor.setMarkedText(
      "変換中", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    popover.commitEditing()
    XCTAssertEqual(texts(popover), ["一変換中"])
  }
}
