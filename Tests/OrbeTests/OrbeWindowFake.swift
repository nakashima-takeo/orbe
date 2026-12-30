import AppKit

@testable import Orbe

class OrbeWindowFake: OrbeWindow {
  var isKey = false {
    didSet {
      guard isKey != oldValue else { return }
      NotificationCenter.default.post(
        name: isKey ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification,
        object: self)
    }
  }
  var pointer = NSPoint(x: -10_000, y: -10_000)
  var isFullScreen = false
  var isScreenOpen = true
  var isUnoccluded: Bool? {
    didSet {
      NotificationCenter.default.post(
        name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }
  }
  var bringToFrontCount = 0
  private var pendingSheets:
    [(sheet: NSWindow, completion: ((NSApplication.ModalResponse) -> Void)?)] = []

  override var isKeyWindow: Bool { isKey }
  override var isOpen: Bool { isScreenOpen }
  override var hasBeenOpened: Bool { bringToFrontCount > 0 }
  override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
  override var screen: NSScreen? { super.screen ?? (isVisible ? NSScreen.screens.first : nil) }
  override var styleMask: NSWindow.StyleMask {
    get { isFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
    set { super.styleMask = newValue }
  }
  override var occlusionState: NSWindow.OcclusionState {
    isUnoccluded.map { $0 ? .visible : [] } ?? super.occlusionState
  }
  override func bringToFront() {
    bringToFrontCount += 1
    isScreenOpen = true
  }

  override func beginSheet(
    _ sheetWindow: NSWindow,
    completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
  ) {
    pendingSheets.append((sheetWindow, handler))
  }

  override func beginCriticalSheet(
    _ sheetWindow: NSWindow,
    completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
  ) {
    pendingSheets.append((sheetWindow, handler))
  }

  override var attachedSheet: NSWindow? { pendingSheets.first?.sheet }

  override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
    guard let index = pendingSheets.firstIndex(where: { $0.sheet === sheetWindow }) else { return }
    pendingSheets.remove(at: index).completion?(returnCode)
  }
}
