import AppKit

enum IMEComposition {
  static func composingTextView(in window: NSWindow?) -> NSTextView? {
    guard let textView = window?.firstResponder as? NSTextView, textView.hasMarkedText() else {
      return nil
    }
    return textView
  }
}
