import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension EditorSearchTests {
  private func key(_ characters: String, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow)
    -> NSEvent
  {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: characters,
      charactersIgnoringModifiers: characters, isARepeat: false,
      keyCode: characters == "\u{1b}" ? 53 : 36)!
  }

  func testTypingInTheFieldFindsAndItsKeysStepAndClose() throws {
    let hosted = try host(" one one one\n")
    let pane = hosted.pane
    let surface = hosted.document.surface
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("f")))
    pumpMain(until: { self.focusIsInFindField(hosted) }, "欄に焦点")
    let field = try XCTUnwrap(hosted.window.firstResponder as? NSTextView)

    field.insertText("one", replacementRange: NSRange(location: 0, length: 0))
    pumpMain(until: { pane.search.matches.count == 3 }, "打った字で探す")
    XCTAssertEqual(surface.selectedRange, NSRange(location: 1, length: 3), "前提: 最初の一致を選ぶ")

    deliverKeyDown(key("\r", in: hosted.window), to: hosted.window)
    pumpMain(until: { surface.selectedRange == NSRange(location: 5, length: 3) }, "↵ で次の一致")
    deliverKeyDown(key("\r", .shift, in: hosted.window), to: hosted.window)
    pumpMain(until: { surface.selectedRange == NSRange(location: 1, length: 3) }, "⇧↵ で前の一致")

    let end = NSRange(location: field.string.utf16.count, length: 0)
    field.setSelectedRange(end)
    field.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: end)
    deliverKeyDown(key("\u{1b}", in: hosted.window), to: hosted.window)
    flush(hosted.window)
    XCTAssertNotNil(pane.findField.model, "変換中の esc では欄は消えない")
    field.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: end)

    deliverKeyDown(key("\u{1b}", in: hosted.window), to: hosted.window)
    flush(hosted.window)
    XCTAssertNil(pane.findField.model, "esc で欄が消える")
  }

  func testPressingTheFieldFromTheTextFocusesIt() throws {
    let hosted = try host(" one one\n")
    let pane = hosted.pane
    placeOffscreen(hosted.window)
    pane.showSearch()
    pumpMain(until: { self.focusIsInFindField(hosted) }, "前提: 欄に焦点")
    hosted.window.makeFirstResponder(hosted.document.surface.placeView)
    pumpMain(until: { pane.findField.isFocused == false }, "前提: 焦点は本文")
    let input = try XCTUnwrap(findFieldView(pane))
    let frame = pane.convert(input.bounds, from: input)

    try click(pane, at: NSPoint(x: frame.midX, y: frame.midY))
    pumpMain(until: { self.focusIsInFindField(hosted) }, "押した欄に焦点が入る")
  }
}
