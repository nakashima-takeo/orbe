import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// Stash ポップオーバーの選択・その場編集・キーの配送・項目の表示形を守る。
///
/// 壊れると何が起きるか: 編集欄の改行や矢印を一覧が奪って別の Stash を送る、書いている途中の文が別のカードへ
/// 移っただけで消える、削除で選択が飛んで意図しない項目を送る。
@MainActor
final class HarnessStashPopoverTests: PaletteCardWindowTestCase {
  private let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
  private let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
  private let right = String(UnicodeScalar(NSEvent.SpecialKey.rightArrow.rawValue)!)

  /// 新しい順に `texts` を持つ会話のポップオーバー。
  private func makePopover(_ texts: [String]) -> HarnessStashPopoverModel {
    let items = texts.enumerated().map {
      HarnessStashItem(seq: texts.count - $0.offset, text: $0.element)
    }
    return HarnessStashPopoverModel(
      workspaceId: UUID(), tabId: 1,
      stream: .preview(screenMode: .stream(banner: nil), stashItems: items))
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

  /// 実窓で、一覧では矢印と `→` が選択と編集に働き、編集欄では改行・矢印・`Esc` が欄に届く。`⌘↵` は追加を確定し、
  /// 編集を終えると一覧のキーが再び働く。
  func testKeysReachEditorWhileEditingAndReturnToListAfterward() throws {
    let popover = makePopover(["二", "一"])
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
    pumpMain(until: { window.firstResponder is MessageTextView }, "編集欄に焦点が入る")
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
    pumpMain(until: { !(window.firstResponder is MessageTextView) }, "編集欄が外れる")
    send(125, down, to: window)
    XCTAssertEqual(popover.selectedRow, .add, "一覧のキーへ戻る")

    send(36, "\r", to: window)
    pumpMain(until: { window.firstResponder is MessageTextView }, "追加欄に焦点が入る")
    send(0, "a", to: window)
    send(36, "\r", .command, to: window)
    XCTAssertEqual(texts(popover), ["a", "二", "一"], "⌘↵ は追加")
    XCTAssertNil(popover.editedRow)
    pumpMain(until: { !(window.firstResponder is MessageTextView) }, "追加欄が外れる")
    send(53, "\u{1B}", to: window)
    XCTAssertEqual(dismissed, 1, "一覧の Esc は閉じる")
  }

  /// 変換中の字は、クリックで保存・追加・閉鎖しても確定して残る。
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
    pumpMain(until: { window.firstResponder is MessageTextView }, "編集欄に焦点が入る")
    let editor = try XCTUnwrap(window.firstResponder as? MessageTextView)
    editor.setMarkedText(
      "変換中", selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    popover.commitEditing()
    XCTAssertEqual(texts(popover), ["一変換中"])
  }

  /// カードの表示は無害化した先頭だけを使い、正しいスキル名のときだけ `/<名前>` を分ける。
  func testPreviewTextSeparatesValidSkillNameAndSanitizes() {
    let skill = HarnessStashPreviewText("\n /review  差分を\n見て ")
    XCTAssertEqual(skill.skill, "/review")
    XCTAssertEqual(skill.body, "差分を\n見て")
    XCTAssertEqual(HarnessStashPreviewText("/review").skill, "/review")
    XCTAssertNil(HarnessStashPreviewText("/usr/bin を確認").skill)
    XCTAssertEqual(HarnessStashPreviewText("/usr/bin を確認").body, "/usr/bin を確認")
    XCTAssertEqual(HarnessStashPreviewText("a\u{1B}[31mb\u{202E}c").body, "abc")
    XCTAssertEqual(HarnessStashPreviewText("1\n2\n3\n4\n5").body, "1\n2\n3\n4")
  }
}
