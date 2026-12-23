import AppKit

/// 主窓の main の得失。chrome と最前面固定の装飾の前面／退いた姿は、key でなく main で決める（Orbe のメニューやダイアログが
/// key の間も窓は前面）。
extension WindowController {
  func windowDidBecomeMain(_ notification: Notification) { mainDidChange() }

  func windowDidResignMain(_ notification: Notification) { mainDidChange() }

  private func mainDidChange() {
    model.windowIsMain = window.isMainWindow
    syncWindowPinPresentation()
  }
}
