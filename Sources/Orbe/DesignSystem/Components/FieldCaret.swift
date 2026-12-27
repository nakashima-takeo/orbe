import AppKit
import SwiftUI

enum FieldCaret {
  static func isAtEnd(in window: NSWindow?) -> Bool {
    guard let textView = window?.firstResponder as? NSTextView else { return true }
    return !textView.hasMarkedText()
      && textView.selectedRange() == NSRange(location: textView.string.utf16.count, length: 0)
  }
}

struct FieldCaretOnReturn<Focus: Equatable>: NSViewRepresentable {
  let focus: Focus?
  let card: Focus
  let field: Focus
  var isEnabled = true

  func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

  func updateNSView(_ nsView: NSView, context: Context) {
    defer { context.coordinator.last = focus }
    guard isEnabled, context.coordinator.last == card, focus == field else { return }
    (nsView.window?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator { var last: Focus? }
}
