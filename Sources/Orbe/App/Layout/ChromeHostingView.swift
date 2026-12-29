import SwiftUI

final class ChromeHostingView: NSHostingView<AppShell> {
  var onWindowCommand: ((WindowCommand) -> Bool)?
  var onOverlayKeyEquivalent: ((NSEvent) -> Bool)?

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.contains(.command),
      let receiver = window?.firstResponder as? InputMethodKeyEquivalents,
      receiver.offerKeyEquivalentToInputMethod(event)
    {
      return true
    }
    if onOverlayKeyEquivalent?(event) == true { return true }
    if let command = Keybindings.chromeAction(for: event)?.windowCommand,
      command.availableWithoutTabs,
      onWindowCommand?(command) == true
    {
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}
