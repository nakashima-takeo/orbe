import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
class PaletteCardWindowTestCase: OrbeTestCase {
  func awaitFieldFocus(_ window: NSWindow, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(until: { window.firstResponder is NSTextView }, "入力欄に焦点が入る", file: file, line: line)
  }

  func send(
    _ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [],
    repeating: Bool = false, to window: NSWindow
  ) {
    guard
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: repeating, keyCode: keyCode)
    else { return XCTFail("キーイベントを作れない") }
    deliverKeyDown(event, to: window)
    flush(window)
  }

  func click(
    _ point: NSPoint, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line
  ) {
    deliverClick(at: point, in: window, file: file, line: line)
    flush(window)
  }

  func host(_ content: NSView, size: NSSize) -> NSWindow {
    let window = OrbeWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: size),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = content
    holdUntilTestEnds(window)
    flush(window)
    return window
  }

  func mount(_ model: PaletteModel) -> NSWindow {
    let windowHeight: CGFloat = 500
    return host(
      NSHostingView(rootView: PaletteCard(model: model, maxHeight: windowHeight).frame(width: 560)),
      size: NSSize(width: 600, height: windowHeight))
  }
}
