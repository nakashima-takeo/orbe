import AppKit
import GhosttyKit

extension WindowController {
  static func shouldBeTranslucent(percent: Int, isFullScreen: Bool) -> Bool {
    percent < 100 && !isFullScreen
  }

  func syncWindowOpacity() {
    let settings = activeEffectiveSettings()
    let percent = settings[SettingKeys.backgroundOpacity]
    let isFullScreen = window.styleMask.contains(.fullScreen)
    let translucent = Self.shouldBeTranslucent(percent: percent, isFullScreen: isFullScreen)
    window.isOpaque = !translucent
    window.backgroundColor =
      translucent ? .white.withAlphaComponent(0.001) : .windowBackgroundColor
    chromeTranslucency.update(
      percent: percent, isFullScreen: isFullScreen, blur: settings[SettingKeys.backgroundBlur])
  }

  func syncWindowBlur() {
    guard !window.styleMask.contains(.fullScreen) else { return }
    ghostty_set_window_background_blur(
      Ghostty.shared.app, Unmanaged.passUnretained(window).toOpaque())
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    reportVisibility()
    syncWindowOpacity()
    syncWindowBlur()
  }
  func windowDidExitFullScreen(_ notification: Notification) {
    reportVisibility()
    syncWindowOpacity()
    syncWindowBlur()
    setWindowPinFullScreen(false)
  }
}
