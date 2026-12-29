import AppKit

extension NSAlert {
  @discardableResult
  func runAppModal() -> NSApplication.ModalResponse {
    window.level = .modalPanel
    return runModal()
  }
}

extension NSOpenPanel {
  func runAppModal() -> NSApplication.ModalResponse {
    level = .modalPanel
    return runModal()
  }
}
