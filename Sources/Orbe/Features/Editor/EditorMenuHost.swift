import SwiftUI

class EditorMenuHost<Content: View>: NSHostingView<Content> {
  var menuAt: (NSPoint) -> NSMenu? = { _ in nil }

  override func menu(for event: NSEvent) -> NSMenu? {
    menuAt(convert(event.locationInWindow, from: nil))
  }
}
