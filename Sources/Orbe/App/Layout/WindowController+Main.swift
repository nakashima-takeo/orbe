import AppKit

extension WindowController {
  func windowDidBecomeMain(_ notification: Notification) { mainDidChange() }

  func windowDidResignMain(_ notification: Notification) { mainDidChange() }

  private func mainDidChange() {
    model.windowIsMain = window.isMainWindow
    syncWindowPinPresentation()
  }
}
