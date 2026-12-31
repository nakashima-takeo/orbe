import AppKit

extension WindowController {
  func windowDidResize(_ notification: Notification) {
    pinAuraController?.syncFrame()
    DispatchQueue.main.async { [weak self] in self?.refreshHarnessPopoverAnchor() }
    guard !isApplyingRestoredSize else { return }
    session.rememberWindowSize(
      WindowSize(width: Double(window.frame.size.width), height: Double(window.frame.size.height)))
  }

  func restoreWindowSize(_ size: WindowSize?) {
    guard let size else { return }
    store.setWindowSize(size)
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame.size
    let width = min(size.width, Double(visible?.width ?? .greatestFiniteMagnitude))
    let height = min(size.height, Double(visible?.height ?? .greatestFiniteMagnitude))
    isApplyingRestoredSize = true
    window.setFrame(
      NSRect(x: window.frame.origin.x, y: window.frame.origin.y, width: width, height: height),
      display: false)
    isApplyingRestoredSize = false
    window.contentView?.layoutSubtreeIfNeeded()
  }
}
