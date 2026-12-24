import AppKit

/// responder へ直接届ける合成イベント（窓の `sendEvent` は通さない）。
extension NSEvent {
  /// `point` は窓座標。`clickCount` は何回目の押下か（2 ならダブルクリックの 2 回目）。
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

  /// キーを離した出来事。
  static func keyRelease(_ chars: String) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
      keyCode: 0)!
  }
}

extension NSView {
  /// この view の座標の点で起きたマウスのイベント（窓に載っていなければ窓番号 0）。
  func mouseEvent(
    _ type: NSEvent.EventType, at point: NSPoint, modifierFlags: NSEvent.ModifierFlags = []
  ) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: convert(point, to: nil), modifierFlags: modifierFlags, timestamp: 0,
      windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
      pressure: 1)!
  }

  /// 窓座標で見た中心点。
  var centerInWindow: NSPoint {
    convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
  }
}
