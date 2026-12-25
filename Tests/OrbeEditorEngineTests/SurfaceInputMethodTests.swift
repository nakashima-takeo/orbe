import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceInputMethodTests: EngineTestCase {
  func testLiveConversionStaysInStepWithTheText() throws {
    let opened = try open("let a = \n")
    _ = host(opened)
    fakeInputMethod(opened)
    opened.surface.selectedRange = NSRange(location: 8, length: 0)
    replay(
      [
        .mark("k"), .mark("か"), .mark("かn"), .mark("かな"),
        .mark("仮名", selected: NSRange(location: 0, length: 2)), .insert("仮名"),
      ], on: opened)
    XCTAssertEqual(text(opened.document), "let a = 仮名\n")
    XCTAssertEqual(opened.surface.caretLocation, 10)
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    undo.undo()
    XCTAssertEqual(text(opened.document), "let a = \n", "確定は 1 回の undo で戻り、読みは履歴に出ない")
    XCTAssertFalse(undo.canUndo)
    undo.redo()
    XCTAssertEqual(text(opened.document), "let a = 仮名\n")
  }

  func testCommitJoinsTheTypingAndTheNextCompositionFollowsInOneFrame() throws {
    let opened = try open("")
    _ = host(opened)
    let context = fakeInputMethod(opened)
    type(opened, "ab")
    replay([.mark("か")], on: opened)
    let revision = opened.surface.drawn.revision
    context.onEvent = { [self] client in
      client.insertText("か", replacementRange: IMECall.notFound)
      assertConsistent(opened, "確定の直後")
      client.setMarkedText(
        "き", selectedRange: NSRange(location: 1, length: 0), replacementRange: IMECall.notFound)
      assertConsistent(opened, "次の未確定の直後")
    }
    try key(opened, "k")
    XCTAssertEqual(opened.surface.drawn.revision, revision + 1, "描く材料は打鍵の後の 1 回")
    XCTAssertEqual(text(opened.document), "abかき")
    XCTAssertEqual(opened.surface.placed.view.markedRange(), NSRange(location: 3, length: 1))
    context.onEvent = nil
    replay([.insert("木")], on: opened)
    XCTAssertEqual(text(opened.document), "abか木")
    let undo = try XCTUnwrap(opened.surface.placed.view.undoManager)
    undo.undo()
    XCTAssertEqual(text(opened.document), "", "確定は前後の打鍵と同じまとまり")
    assertUndoRoundTrip(opened, first: "", last: "abか木")
  }

  func testInputMethodLineBreaksFollowTheDocument() throws {
    let opened = try open("a\r\n")
    _ = host(opened)
    fakeInputMethod(opened)
    opened.surface.selectedRange = NSRange(location: 1, length: 0)
    replay([.mark("x\ny", selected: NSRange(location: 3, length: 0))], on: opened)
    XCTAssertEqual(text(opened.document), "ax\r\ny\r\n")
    XCTAssertEqual(opened.surface.placed.view.markedRange(), NSRange(location: 1, length: 4))
    XCTAssertEqual(
      opened.surface.placed.view.selectedRange(), NSRange(location: 5, length: 0), "y の後")
    replay([.insert("p\nq")], on: opened)
    XCTAssertEqual(text(opened.document), "ap\r\nq\r\n")
  }

  func testAccentReplacesTheTypedLetter() throws {
    let opened = try open("")
    _ = host(opened)
    fakeInputMethod(opened)
    type(opened, "cafe")
    replay([.insert("é", replacement: NSRange(location: 3, length: 1))], on: opened)
    XCTAssertEqual(text(opened.document), "café")
    XCTAssertEqual(opened.surface.caretLocation, 4)
    try XCTUnwrap(opened.surface.placed.view.undoManager).undo()
    XCTAssertEqual(text(opened.document), "cafe")
  }

  func testTheInputMethodSelectionStaysInsideTheComposition() throws {
    let opened = try open("")
    _ = host(opened)
    fakeInputMethod(opened)
    var notified: [NSRange] = []
    let surface = opened.surface
    opened.document.onSelectionChange = { notified.append(surface.selectedRange) }
    replay([.mark("かなかな", selected: NSRange(location: 0, length: 2))], on: opened)
    XCTAssertEqual(opened.surface.placed.view.selectedRange(), NSRange(location: 0, length: 2))
    XCTAssertEqual(notified, [NSRange(location: 4, length: 0)])
    XCTAssertEqual(opened.surface.drawn.caret.carets, [], "文節を選んでいる間は主のキャレットを描かない")
    replay([.mark("かなかな", selected: NSRange(location: 1, length: 0))], on: opened)
    XCTAssertEqual(opened.surface.drawn.caret.carets, [1], "IME の注目位置のキャレット")
  }

  func testKeyEquivalentsGoToTheInputMethodFirst() throws {
    let opened = try open("ab\n")
    _ = host(opened)
    let context = fakeInputMethod(opened)
    let view = opened.surface.placed.view
    let key = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
        context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false,
        keyCode: 6))
    XCTAssertFalse(view.offerKeyEquivalentToInputMethod(key))
    XCTAssertEqual(context.events, 0, "変換中でなければ渡さない")

    replay([.mark("か")], on: opened)
    context.onEvent = { $0.doCommand(by: #selector(NSResponder.moveLeft(_:))) }
    XCTAssertFalse(view.offerKeyEquivalentToInputMethod(key), "コマンドが届いた＝IME は使わなかった")
    XCTAssertEqual(opened.surface.caretLocation, 1, "届いたコマンドは実行しない")
    XCTAssertTrue(view.hasMarkedText())

    context.onEvent = {
      $0.setMarkedText(
        "かn", selectedRange: NSRange(location: 2, length: 0), replacementRange: IMECall.notFound)
    }
    XCTAssertTrue(view.offerKeyEquivalentToInputMethod(key), "IME が使った")
    XCTAssertEqual(text(opened.document), "かnab\n")

    context.onEvent = {
      $0.insertText("かん", replacementRange: IMECall.notFound)
      $0.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }
    XCTAssertFalse(view.offerKeyEquivalentToInputMethod(key))
    XCTAssertEqual(text(opened.document), "かんab\n", "確定した文字が入り、キーは呼び手の順で流れる")
    XCTAssertFalse(view.hasMarkedText())
  }

  func testSubstitutionsAndPredictionsAreOff() throws {
    let opened = try open("")
    let view = opened.surface.placed.view
    for trait in [
      view.autocorrectionType, view.spellCheckingType, view.grammarCheckingType,
      view.smartQuotesType,
      view.smartDashesType, view.smartInsertDeleteType, view.textReplacementType,
      view.dataDetectionType, view.linkDetectionType, view.textCompletionType,
      view.inlinePredictionType,
    ] {
      XCTAssertEqual(trait, .no)
    }
    XCTAssertEqual(view.writingToolsBehavior, .none)
    XCTAssertEqual(view.mathExpressionCompletionType, .no)
  }

  func testMarkedTextIsDrawnInTheSameFrame() throws {
    let opened = try open("\n")
    _ = host(opened, size: CGSize(width: 400, height: 80))
    fakeInputMethod(opened)
    let clauses = NSMutableAttributedString(string: "aaaa")
    clauses.addAttributes(
      [
        .markedClauseSegment: 0, .underlineStyle: NSUnderlineStyle.thick.rawValue,
        .underlineColor: NSColor.clear,
      ], range: NSRange(location: 0, length: 2))
    clauses.addAttributes(
      [.markedClauseSegment: 1, .underlineStyle: NSUnderlineStyle.single.rawValue],
      range: NSRange(location: 2, length: 2))
    replay([.markAttributed(clauses, selected: NSRange(location: 0, length: 2))], on: opened)
    let config = opened.surface.config
    let column = config.columnWidth(lineCount: 2)
    let rowTop = (config.topInset * 2).rounded()
    let underline = Int((rowTop + (config.baseline * 2).rounded() + 3).rounded()) + 1
    let x = { (offset: Int) in
      Int(
        ((column
          + opened.surface.bodySite.editingEnvironment()!.geometry.x(ofColumn: offset, row: 0)) * 2)
          .rounded())
    }
    let image = try XCTUnwrap(opened.surface.snapshot())
    XCTAssertEqual(
      Array(pixel(image, x: (x(0) + x(2)) / 2, y: underline).prefix(3)), [204, 204, 204],
      "選んでいる文節は本文の色")
    let other = pixel(image, x: (x(2) + x(4)) / 2, y: underline)
    XCTAssertGreaterThan(other[3], 0, "他の文節にも下線")
    XCTAssertLessThan(other[3], 255, "他の文節は灰色")
    XCTAssertEqual(pixel(image, x: x(2), y: underline)[3], 0, "文節の境は空ける")
    replay([.mark("aa")], on: opened)
    let filled = try XCTUnwrap(opened.surface.snapshot())
    let top = Int(rowTop) + 1
    XCTAssertGreaterThan(pixel(filled, x: (x(0) + x(2)) / 2, y: top)[3], 0, "属性の無い文字列は地で塗る")
  }
}
