import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension SurfaceInputMethodTests {
  func testUndoWhileReconvertingRestoresTheReplacedText() throws {
    let opened = try open("")
    _ = host(opened)
    fakeInputMethod(opened)
    type(opened, "かんじ")
    replay(
      [
        .mark("かんじ", replacement: NSRange(location: 0, length: 3)),
        .mark("漢字", selected: NSRange(location: 0, length: 2)),
      ], on: opened)
    opened.surface.placed.view.undo(nil)
    XCTAssertEqual(text(opened.document), "かんじ", "置き換えた元の字が戻る")
    XCTAssertFalse(opened.surface.placed.view.hasMarkedText())
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 3, length: 0))
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    undo.undo()
    XCTAssertEqual(text(opened.document), "", "履歴は打鍵の 1 要素だけ")
    XCTAssertFalse(undo.canUndo)
  }

  func testUndoWhileComposingOverASelectionRestoresIt() throws {
    let opened = try open("")
    _ = host(opened)
    fakeInputMethod(opened)
    type(opened, "xyz")
    opened.surface.selectedRange = NSRange(location: 0, length: 3)
    replay([.mark("か")], on: opened)
    XCTAssertEqual(text(opened.document), "か")
    opened.surface.placed.view.undo(nil)
    XCTAssertEqual(text(opened.document), "xyz")
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 0, length: 3), "選択も戻る")
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    undo.undo()
    XCTAssertEqual(text(opened.document), "", "履歴は変換の前のまま")
    XCTAssertFalse(undo.canUndo)
    replay([.mark("き")], on: opened)
    opened.surface.placed.view.redo(nil)
    XCTAssertEqual(text(opened.document), "")
    XCTAssertTrue(undo.canRedo, "やり直しの履歴を失わない")
  }

  func testReplacingFromDiskWhileReconvertingIsOneUndo() throws {
    let opened = try open("")
    _ = host(opened)
    fakeInputMethod(opened)
    type(opened, "かんじ")
    replay(
      [
        .mark("かんじ", replacement: NSRange(location: 0, length: 3)),
        .mark("漢字", selected: NSRange(location: 0, length: 2)),
      ], on: opened)
    opened.surface.replaceAll(with: "new\n")
    XCTAssertEqual(text(opened.document), "new\n")
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    undo.undo()
    XCTAssertEqual(text(opened.document), "かんじ")
    undo.undo()
    XCTAssertEqual(text(opened.document), "")
  }

  func testTheInputMethodsOwnCancelWhileReconvertingKeepsTheTextAsOneUndo() throws {
    let opened = try open("")
    _ = host(opened)
    fakeInputMethod(opened)
    type(opened, "かんじ")
    replay(
      [
        .mark("かんじ", replacement: NSRange(location: 0, length: 3)),
        .mark("漢字", selected: NSRange(location: 0, length: 2)), .mark(""),
      ], on: opened)
    XCTAssertEqual(text(opened.document), "", "未確定を消した本文のまま")
    XCTAssertFalse(opened.surface.placed.view.hasMarkedText())
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    undo.undo()
    XCTAssertEqual(text(opened.document), "かんじ", "再変換の前へ戻る")
    undo.undo()
    XCTAssertEqual(text(opened.document), "")
    XCTAssertFalse(undo.canUndo)
  }

  func testUnmarkKeepsTheTextAsCommitted() throws {
    let opened = try open("")
    _ = host(opened)
    let context = fakeInputMethod(opened)
    replay([.mark("か"), .mark("かな"), .unmark], on: opened)
    XCTAssertEqual(text(opened.document), "かな")
    XCTAssertFalse(opened.surface.placed.view.hasMarkedText())
    XCTAssertEqual(context.discards, 0)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    undo.undo()
    XCTAssertEqual(text(opened.document), "")
  }

  func testCallsWhileDiscardingAreIgnored() throws {
    let opened = try open("one\n")
    _ = host(opened)
    let context = fakeInputMethod(opened)
    replay([.mark("あ")], on: opened)
    context.onDiscard = { $0.insertText("あ", replacementRange: IMECall.notFound) }
    try click(opened, row: 0, column: 4)
    XCTAssertEqual(text(opened.document), "あone\n", "確定した字は 1 回だけ")
    replay([.mark("い")], on: opened)
    context.onDiscard = {
      $0.setMarkedText(
        "い", selectedRange: NSRange(location: 1, length: 0), replacementRange: IMECall.notFound)
    }
    opened.surface.selectedRange = NSRange(location: 0, length: 0)
    XCTAssertFalse(opened.surface.placed.view.hasMarkedText(), "捨てさせた後に未確定が残らない")
    XCTAssertEqual(text(opened.document).filter { $0 == "い" }.count, 1)
  }

  func testOtherEntriesCommitInTheSameTransaction() throws {
    let opened = try open("ab\n")
    let window = host(opened)
    let context = fakeInputMethod(opened)
    let hostSide = RecordingHost()
    opened.surface.host = hostSide
    let board = privatePasteboard(opened)
    let view = opened.surface.placed.view
    func once(_ message: String, notifies: Bool = true, _ body: () throws -> Void) rethrows {
      board.declareTypes([.string], owner: nil)
      board.setString("z", forType: .string)
      replay([.mark("か")], on: opened)
      let revision = opened.surface.drawn.revision
      let discards = context.discards
      try body()
      XCTAssertFalse(view.hasMarkedText(), message)
      XCTAssertEqual(opened.surface.drawn.revision, revision + 1, message)
      XCTAssertEqual(context.discards, discards + (notifies ? 1 : 0), "\(message): IME に知らせる")
    }
    once("コピー") { view.copy(nil) }
    once("ペースト") { view.paste(nil) }
    once("カット") { view.cut(nil) }
    once("サービスへ送る") { _ = view.writeSelection(to: board, types: [.string]) }
    once("サービスの返し") { _ = view.readSelection(from: board) }
    try once("右クリック") {
      _ = view.menu(
        for: try XCTUnwrap(
          NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: view.convert(point(opened, row: 0, column: 0), to: nil), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)))
    }
    once("ドロップ") {
      _ = view.performDragOperation(
        FakeDraggingInfo(
          at: view.convert(point(opened, row: 0, column: 0), to: nil), pasteboard: board,
          operations: .copy))
    }
    let pressed = point(opened, row: 0, column: 1)
    try once("クリックの押下") { try mouse(opened, .leftMouseDown, at: pressed) }
    try mouse(opened, .leftMouseUp, at: pressed)
    once("外からの選択") { opened.surface.selectedRange = NSRange(location: 0, length: 0) }
    once("コマンド") { opened.surface.editor.perform(.move(.right, extending: false)) }
    try once("保存") { try opened.document.save() }
    once("丸ごと置き換え") { opened.surface.replaceAll(with: "cd\n") }
    once("IME の確定", notifies: false) { replay([.insert("か")], on: opened) }
    once("IME の unmarkText", notifies: false) { replay([.unmark], on: opened) }
    once("IME 自身の取り消し", notifies: false) { replay([.mark("")], on: opened) }
    once("焦点の喪失") { window.makeFirstResponder(nil) }
    once("読むだけにする") { opened.surface.isEditable = false }
  }

  func testLeavingTheWindowCommitsTheComposition() throws {
    let opened = try open("ab\n")
    let window = host(opened)
    let context = fakeInputMethod(opened)
    replay([.mark("か")], on: opened)
    window.contentView = nil
    XCTAssertFalse(opened.surface.placed.view.hasMarkedText())
    XCTAssertEqual(text(opened.document), "かab\n")
    XCTAssertEqual(context.discards, 1)
  }

  func testReplacingCommittedTextIsItsOwnUndoEvenWhenOnlyAppending() throws {
    let opened = try open("")
    _ = host(opened)
    fakeInputMethod(opened)
    type(opened, "ab")
    replay(
      [.mark("abc", replacement: NSRange(location: 0, length: 2)), .insert("abc")], on: opened)
    XCTAssertEqual(text(opened.document), "abc")
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    undo.undo()
    XCTAssertEqual(text(opened.document), "ab", "変換だけが戻る")
  }

  func testUndoingACommitRestoresTheSelectionBeforeTheComposition() throws {
    let opened = try open("xyz\n")
    _ = host(opened)
    fakeInputMethod(opened)
    opened.surface.selectedRange = NSRange(location: 1, length: 2)
    replay([.mark("か"), .mark("かな"), .insert("仮名")], on: opened)
    XCTAssertEqual(text(opened.document), "x仮名\n")
    try XCTUnwrap(opened.surface.placed.view.undoManager).undo()
    XCTAssertEqual(text(opened.document), "xyz\n")
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 1, length: 2))
  }

  func testInsertTextIgnoresAReplacementRangeOutsideTheText() throws {
    let opened = try open("0123456789")
    _ = host(opened)
    fakeInputMethod(opened)
    opened.surface.selectedRange = NSRange(location: 5, length: 0)
    type(opened, "a")
    replay(
      [
        .insert("x", replacement: NSRange(location: 12, length: 0)),
        .insert("y", replacement: NSRange(location: 9, length: 5)),
      ], on: opened)
    XCTAssertEqual(text(opened.document), "01234axy56789")
    XCTAssertEqual(opened.surface.caretLocation, 8)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    undo.undo()
    XCTAssertEqual(text(opened.document), "0123456789")
    XCTAssertFalse(undo.canUndo)
  }
}
