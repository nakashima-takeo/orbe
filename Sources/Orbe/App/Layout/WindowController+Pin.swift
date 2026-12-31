import AppKit

extension WindowController {
  func toggleWindowPin() {
    windowPin.toggle()
    syncWindowPinPresentation()
  }

  func setWindowPinFullScreen(_ isFullScreen: Bool) {
    windowPin.isFullScreen = isFullScreen
    syncWindowPinPresentation()
  }

  func syncWindowPinPresentation() {
    if windowPin.isPinned {
      window.collectionBehavior = windowPin.windowCollectionBehavior
      window.level = windowPin.windowLevel
    } else {
      window.level = windowPin.windowLevel
      window.collectionBehavior = windowPin.windowCollectionBehavior
    }
    model.windowPinShown = windowPin.showsBorder
    model.windowPinFlashToken = windowPin.flashToken

    let showsAura = windowPin.showsAura(parentIsVisible: window.isVisible)
    if showsAura, pinAuraController == nil {
      pinAuraController = WindowPinAuraController(parent: window)
    }
    pinAuraController?.sync(visible: showsAura, isMain: model.windowIsMain)
  }

  func keepAppModalAbovePinnedWindow() {
    guard windowPin.effectivePinned else { return }
    NSApp.modalWindow?.level = .modalPanel
  }

  func windowWillEnterFullScreen(_ notification: Notification) {
    setWindowPinFullScreen(true)
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    reportVisibility()
    setWindowPinFullScreen(false)
  }

  func windowDidFailToExitFullScreen(_ window: NSWindow) {
    reportVisibility()
  }

  func windowWillMiniaturize(_ notification: Notification) {
    windowPin.isMiniaturized = true
    syncWindowPinPresentation()
  }

  func windowDidDeminiaturize(_ notification: Notification) {
    windowPin.isMiniaturized = false
    syncWindowPinPresentation()
  }

  func windowDidMove(_ notification: Notification) {
    pinAuraController?.syncFrame()
  }

  func windowWillClose(_ notification: Notification) {
    pinAuraController?.teardown()
  }
}
