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
  var isFullScreen = false {
    didSet {
      guard isFullScreen != oldValue else { return }
      NotificationCenter.default.post(
        name: isFullScreen
          ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification,
        object: self)
    }
  }
  var isSwitchingToFullScreen = false
  var isScreenOpen = true
  private(set) var bringToFrontCount = 0
  private var pendingSheets:
    [(sheet: NSWindow, completion: ((NSApplication.ModalResponse) -> Void)?)] = []

  override var isKeyWindow: Bool { isKey }
  override var isOpen: Bool { isScreenOpen }
  override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
  override var screen: NSScreen? { super.screen ?? (isVisible ? NSScreen.screens.first : nil) }
  override var styleMask: NSWindow.StyleMask {
    get {
      isFullScreen || isSwitchingToFullScreen
        ? super.styleMask.union(.fullScreen) : super.styleMask
    }
    set { super.styleMask = newValue }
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

  override var hasBeenOpened: Bool { bringToFrontCount > 0 }

  func startUnopened() {
    isScreenOpen = false
    bringToFrontCount = 0
  }

  override var attachedSheet: NSWindow? { pendingSheets.first?.sheet }

  override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
    guard let index = pendingSheets.firstIndex(where: { $0.sheet === sheetWindow }) else { return }
    pendingSheets.remove(at: index).completion?(returnCode)
  }

  var isUnoccluded: Bool? {
    didSet {
      NotificationCenter.default.post(
        name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }
  }

  override var occlusionState: NSWindow.OcclusionState {
    isUnoccluded.map { $0 ? .visible : [] } ?? super.occlusionState
  }
}
