import AppKit

extension NSAlert {
  @discardableResult
  func runAppModal() -> NSApplication.ModalResponse {
    window.level = .modalPanel
    // runModal は、始まるときに canHide を true に戻す。
    RunLoop.main.perform(inModes: [.modalPanel]) { [window] in window.canHide = false }
    return runModal()
  }
}

extension NSOpenPanel {
  func runAppModal() -> NSApplication.ModalResponse {
    level = .modalPanel
    return runModal()
  }
}
