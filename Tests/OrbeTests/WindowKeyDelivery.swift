import AppKit
import OrbeTestSupport
import XCTest

extension OrbeTestCase {
  func deliverKeyDown(_ event: NSEvent, to window: NSWindow) {
    NSApp.postEvent(event, atStart: true)
    guard
      let dequeued = NSApp.nextEvent(
        matching: .keyDown, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true)
    else { return XCTFail("キーイベントがキューから取れない") }
    window.sendEvent(dequeued)
  }

  func insertText(_ text: String, into window: NSWindow) {
    guard let client = window.firstResponder as? NSTextInputClient else {
      return XCTFail("文字を受ける入力先にフォーカスが無い")
    }
    client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    flush(window)
  }

  func flush(_ window: NSWindow) {
    nextTurn()
    window.contentView?.layoutSubtreeIfNeeded()
  }
}
