import AppKit

enum AppPasteboard {
  nonisolated(unsafe) static var current: NSPasteboard = .general

  @MainActor
  static func copy(_ text: String) {
    let pasteboard = current
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }
}
