import AppKit

extension SurfaceView {
  func perform(_ action: ChromeAction) {
    if let command = action.windowCommand {
      onWindowCommand?(command)
      return
    }
    switch action {
    case .increaseFontSize: surface?.changeFontSize("increase_font_size:1")
    case .decreaseFontSize: surface?.changeFontSize("decrease_font_size:1")
    case .resetFontSize: surface?.changeFontSize("reset_font_size")
    case .find: if !isBehindStatus { showSearch() }
    case .scrollToTop: surface?.performBinding("scroll_to_top")
    case .scrollToBottom: surface?.performBinding("scroll_to_bottom")
    default: break
    }
  }
}
