import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceInputMethodTests {
  func testEscapeWhileComposingDoesNotReachTheHost() throws {
    let opened = try open("ab\n")
    _ = host(opened)
    fakeInputMethod(opened)
    let view = opened.surface.placed.view
    let recorder = RecordingHost()
    opened.surface.host = recorder
    replay([.mark("か")], on: opened)
    view.cancelOperation(nil)
    XCTAssertEqual(recorder.escapes, 0, "変換中は問わない")
    XCTAssertTrue(view.hasMarkedText())
    replay([.insert("か")], on: opened)
    view.cancelOperation(nil)
    XCTAssertEqual(recorder.escapes, 1, "変換中でなければ問う")
  }

  func testUndoAndRedoAreEnabledWhileComposing() throws {
    let opened = try open("")
    _ = host(opened)
    fakeInputMethod(opened)
    let view = opened.surface.placed.view
    func enabled(_ action: Selector) -> Bool {
      view.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
    }
    XCTAssertFalse(enabled(#selector(MetalTextView.undo(_:))))
    XCTAssertFalse(enabled(#selector(MetalTextView.redo(_:))))
    replay([.mark("か")], on: opened)
    XCTAssertTrue(enabled(#selector(MetalTextView.undo(_:))))
    XCTAssertTrue(enabled(#selector(MetalTextView.redo(_:))))
  }

  func testKeyEquivalentsOfferedToTheInputMethodDrawOneFrame() throws {
    let opened = try open("ab\n")
    _ = host(opened)
    let context = fakeInputMethod(opened)
    let view = opened.surface.placed.view
    let key = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
        context: nil, characters: "j", charactersIgnoringModifiers: "j", isARepeat: false,
        keyCode: 38))
    var revision = opened.surface.drawn.revision
    XCTAssertFalse(view.offerKeyEquivalentToInputMethod(key))
    XCTAssertEqual(opened.surface.drawn.revision, revision, "変換中でなければ触れない")

    replay([.mark("か")], on: opened)
    context.onEvent = {
      $0.insertText("か", replacementRange: IMECall.notFound)
      $0.setMarkedText(
        "き", selectedRange: NSRange(location: 1, length: 0), replacementRange: IMECall.notFound)
    }
    revision = opened.surface.drawn.revision
    XCTAssertTrue(view.offerKeyEquivalentToInputMethod(key))
    XCTAssertEqual(text(opened.document), "かきab\n")
    XCTAssertEqual(opened.surface.drawn.revision, revision + 1, "描く材料は 1 回")
  }
}
