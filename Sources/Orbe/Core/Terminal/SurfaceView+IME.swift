import AppKit
import GhosttyKit

extension SurfaceView: NSTextInputClient {
  func hasMarkedText() -> Bool { markedText.length > 0 }

  func markedRange() -> NSRange {
    markedText.length > 0
      ? NSRange(location: 0, length: markedText.length)
      : NSRange(location: NSNotFound, length: 0)
  }

  func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }

  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    let wasEmpty = markedText.length == 0
    switch string {
    case let s as NSAttributedString: markedText = NSMutableAttributedString(attributedString: s)
    case let s as String: markedText = NSMutableAttributedString(string: s)
    default: markedText = NSMutableAttributedString()
    }
    if wasEmpty, markedText.length > 0 { completionEnd() }
    syncPreedit()
  }

  func unmarkText() {
    markedText = NSMutableAttributedString()
    syncPreedit()
  }

  func insertText(_ string: Any, replacementRange: NSRange) {
    let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    unmarkText()
    if keyTextAccumulator != nil {
      keyTextAccumulator?.append(text)
    } else if !text.isEmpty {
      surface?.send(.committedText(text), action: GHOSTTY_ACTION_PRESS, composing: false)
    }
  }

  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  {
    guard markedText.length > 0, let r = Range(range, in: markedText.string) else { return nil }
    return markedText.attributedSubstring(from: NSRange(r, in: markedText.string))
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

  func characterIndex(for point: NSPoint) -> Int { NSNotFound }

  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let surface = surfacePtr, let window else { return .zero }
    var x = 0.0
    var y = 0.0
    var w = 0.0
    var h = 0.0
    ghostty_surface_ime_point(surface, &x, &y, &w, &h)
    let viewRect = NSRect(x: x, y: bounds.height - y - h, width: w, height: h)
    return window.convertToScreen(convert(viewRect, to: nil))
  }

  override func doCommand(by selector: Selector) {
    if offeringKeyEquivalent { commandArrivedWhileOffering = true }
  }

  func syncPreedit() {
    guard let surface = surfacePtr else { return }
    if markedText.length > 0 {
      let s = markedText.string
      s.withCString { ghostty_surface_preedit(surface, $0, UInt(s.utf8.count)) }
    } else {
      ghostty_surface_preedit(surface, nil, 0)
    }
  }
}

extension SurfaceView: InputMethodKeyEquivalents {
  func offerKeyEquivalentToInputMethod(_ event: NSEvent) -> Bool {
    guard hasMarkedText(), let context = inputContext else { return false }
    offeringKeyEquivalent = true
    commandArrivedWhileOffering = false
    defer { offeringKeyEquivalent = false }
    _ = context.handleEvent(event)
    return !commandArrivedWhileOffering
  }
}
