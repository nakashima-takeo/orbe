import AppKit

/// 主窓の最前面固定（⌘⇧P）。
extension WindowController {
  func toggleWindowPin() {
    windowPin.toggle()
    syncWindowPinPresentation()
  }

  func setWindowPinFullScreen(_ isFullScreen: Bool) {
    windowPin.isFullScreen = isFullScreen
    syncWindowPinPresentation()
  }

  /// 固定の状態を、ウィンドウレベル・縁・外側の光へ反映する。
  func syncWindowPinPresentation() {
    // 属性が未指定のまま `.floating` でいる瞬間を作らない（`WindowPinState.windowCollectionBehavior`）。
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

  // 装飾は遷移アニメーションが始まる前に外す。始まってから外すと、縁と光が縮小・拡大する窓からずれて残る。
  func windowWillEnterFullScreen(_ notification: Notification) {
    setWindowPinFullScreen(true)
  }

  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    setWindowPinFullScreen(false)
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
