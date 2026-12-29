import AppKit
import XCTest

extension OrbeTestCase {
  static let offscreenOrigin = NSPoint(x: -20000, y: -20000)

  func placeOffscreen(_ window: NSWindow) {
    guard !window.styleMask.contains(.titled), !window.canBecomeKey else {
      return XCTFail("画面外へ並べられるのは、タイトルバーが無く key になれない窓だけ")
    }
    window.setFrameOrigin(Self.offscreenOrigin)
    window.orderFront(nil)
    FirstMouse.begin()
    addTeardownBlock {
      MainActor.assumeIsolated {
        XCTAssertFalse(window.isShownOnADisplay, "窓が画面と重なっている")
        window.orderOut(nil)
        FirstMouse.end()
      }
    }
  }
}

private enum FirstMouse {
  private nonisolated(unsafe) static var depth = 0
  private nonisolated(unsafe) static var original: IMP?

  private static var method: Method {
    class_getInstanceMethod(NSView.self, #selector(NSView.acceptsFirstMouse(for:)))!
  }

  static func begin() {
    depth += 1
    guard depth == 1 else { return }
    let always: @convention(block) (AnyObject, NSEvent?) -> Bool = { _, _ in true }
    original = method_setImplementation(method, imp_implementationWithBlock(always))
  }

  static func end() {
    depth -= 1
    guard depth == 0, let original else { return }
    imp_removeBlock(method_setImplementation(method, original))
    self.original = nil
  }
}
