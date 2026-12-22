import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// Stash ポップオーバーの選択・その場編集・送信・キーの配送を守る。
///
/// 壊れると何が起きるか: 編集欄の改行や矢印を一覧が奪って別の Stash を送る、別のカードへ移っただけで書いている
/// 途中の文が消える、削除で選択が飛んで意図しない項目を送る。
@MainActor
final class HarnessStashPopoverTests: PaletteCardWindowTestCase {
  private let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
  private let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
  private let right = String(UnicodeScalar(NSEvent.SpecialKey.rightArrow.rawValue)!)

  /// 新しい順に `texts` を持つドラフトのポップオーバー。`onSend` は送った本文を受け取る（接続は始まらない）。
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

  /// 選択は追加の行を含めて端で循環し、選択中の項目が消えたら同じ位置の行へ移る。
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

  /// 書いた文を捨てるのは取り消しだけで、別のカードへ移る・`⌃S`・編集を終える操作では保存する。空白だけの本文は
  /// 項目を書き換えず、追加もしない。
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

  /// 編集中の送信は、書いた文を項目に保存してから送る（送れなくても書いた文が残る）。空白だけなら送らない。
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

  /// 実ウィンドウで、一覧では矢印と `→` が選択と編集に、`Enter` が送信に働き、編集欄では改行・矢印・`Esc` が欄に届く。
  /// `⌘↵` は追加を確定し、編集を終えると一覧のキーが再び働く。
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

  /// `⌘↵` は CapsLock が入っていても、編集欄の文を保存して送る。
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

  /// 追加欄に長い文を書いても、器に許す最大の高さを超えない（ボタンが器の外へ出ない）。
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

  /// 変換中の字は、クリックで保存・追加したり閉じたりしても確定して残る。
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
