import AppKit

@MainActor
protocol InputMethodKeyEquivalents: AnyObject {
  func offerKeyEquivalentToInputMethod(_ event: NSEvent) -> Bool
}
