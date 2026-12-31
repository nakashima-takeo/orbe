import AppKit
import OrbeTestSupport
import XCTest

extension OrbeTestCase {
  func deliverClick(
    at location: NSPoint, in window: NSWindow, clickCount: Int = 1,
    modifierFlags: NSEvent.ModifierFlags = [], whilePressed: () -> Void = {},
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard window.isVisible else {
      return XCTFail("マウスは並んだ窓にしか届かない。先に placeOffscreen で並べる", file: file, line: line)
    }
    let now = ProcessInfo.processInfo.systemUptime
    let eventNumber = MouseEventNumber.next()
    let make = { (type: NSEvent.EventType) in
      NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: modifierFlags,
        timestamp: now, windowNumber: window.windowNumber,
        context: nil, eventNumber: eventNumber, clickCount: clickCount,
        pressure: type == .leftMouseDown ? 1 : 0)!
    }
    let up = make(.leftMouseUp)
    let consumed = PendingMouseRelease.whileSending(up) {
      NSApp.sendEvent(make(.leftMouseDown))
    }
    if !consumed {
      pumpMainOnce()
      whilePressed()
      NSApp.sendEvent(up)
    }
  }

  func deliverRightClick(
    at location: NSPoint, in window: NSWindow,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard window.isVisible else {
      return XCTFail("マウスは並んだ窓にしか届かない。先に placeOffscreen で並べる", file: file, line: line)
    }
    let now = ProcessInfo.processInfo.systemUptime
    let eventNumber = MouseEventNumber.next()
    for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
      let event = NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: [],
        timestamp: now, windowNumber: window.windowNumber,
        context: nil, eventNumber: eventNumber, clickCount: 1,
        pressure: type == .rightMouseDown ? 1 : 0)!
      object_setClass(event, RightButtonEvent.self)
      guard event.window === window, event.locationInWindow == location, event.buttonNumber == 1
      else {
        let arrived = event.window.map { "\($0.windowNumber)" } ?? "無し"
        return XCTFail(
          """
          右クリックのイベントが頼んだものと違う: 窓 \(arrived)（頼んだ窓 \(window.windowNumber)）・\
          点 \(event.locationInWindow)（頼んだ点 \(location)）・ボタン \(event.buttonNumber)・窓の枠 \(window.frame)
          """, file: file, line: line)
      }
      NSApp.sendEvent(event)
    }
  }
}

private final class RightButtonEvent: NSEvent {
  override var buttonNumber: Int { 1 }
}

private enum PendingMouseRelease {
  private typealias NextEventIMP =
    @convention(c) (AnyObject, Selector, UInt64, NSDate?, NSString?, Bool) -> NSEvent?
  private typealias NextEventBlock =
    @convention(block) (AnyObject, UInt64, NSDate?, NSString?, Bool) -> NSEvent?

  private nonisolated(unsafe) static var depth = 0
  private nonisolated(unsafe) static var original: IMP?
  private nonisolated(unsafe) static var pending: NSEvent?

  private static let selector = #selector(NSApplication.nextEvent(matching:until:inMode:dequeue:))

  private static var method: Method {
    class_getInstanceMethod(NSApplication.self, selector)!
  }

  static func whileSending(_ release: NSEvent, body: () -> Void) -> Bool {
    let previous = pending
    pending = release
    begin()
    defer {
      end()
      pending = previous
    }
    body()
    return pending == nil
  }

  private static func begin() {
    depth += 1
    guard depth == 1 else { return }
    let selector = Self.selector
    let originalIMP = method_getImplementation(method)
    let originalFn = unsafeBitCast(originalIMP, to: NextEventIMP.self)
    let block: NextEventBlock = { app, mask, expiration, mode, dequeue in
      if let release = takeIfMatching(mask: mask, expiration: expiration, dequeue: dequeue) {
        return release
      }
      return originalFn(app, selector, mask, expiration, mode, dequeue)
    }
    original = method_setImplementation(method, imp_implementationWithBlock(block))
  }

  private static func end() {
    depth -= 1
    guard depth == 0, let original else { return }
    imp_removeBlock(method_setImplementation(method, original))
    self.original = nil
  }

  private static func takeIfMatching(
    mask: UInt64, expiration: NSDate?, dequeue: Bool
  ) -> NSEvent? {
    guard Thread.isMainThread,
      let release = pending,
      dequeue,
      (mask & NSEvent.EventTypeMask.leftMouseUp.rawValue) != 0,
      let expiration,
      expiration.timeIntervalSinceNow > 0
    else { return nil }
    pending = nil
    return release
  }
}

private enum MouseEventNumber {
  private nonisolated(unsafe) static var current = 0

  static func next() -> Int {
    current += 1
    return current
  }
}
