import AppKit

extension NSEvent {
  static func mouse(
    _ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, clickCount: Int = 1
  ) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount,
      pressure: 1)!
  }

  static func key(
    _ chars: String, _ flags: NSEvent.ModifierFlags = .command, isRepeat: Bool = false
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: 0, windowNumber: 0, context: nil,
      characters: chars, charactersIgnoringModifiers: chars, isARepeat: isRepeat, keyCode: 0)!
  }

  static func specialKey(_ key: SpecialKey, _ flags: ModifierFlags = []) -> NSEvent {
    .key(String(UnicodeScalar(key.rawValue)!), flags)
  }

  static func keyRelease(_ chars: String) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
      keyCode: 0)!
  }
}

extension NSView {
  func mouseEvent(
    _ type: NSEvent.EventType, at point: NSPoint, modifierFlags: NSEvent.ModifierFlags = []
  ) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: convert(point, to: nil), modifierFlags: modifierFlags, timestamp: 0,
      windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
      pressure: 1)!
  }

  var centerInWindow: NSPoint {
    convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
  }
}
