import AppKit

extension SurfaceView {
  func perform(_ action: ChromeAction) {
    if let command = action.windowCommand {
      tab?.requestWindowCommand(command)
      return
    }
    switch action {
    case .increaseFontSize: surface?.performBinding("increase_font_size:1")
    case .decreaseFontSize: surface?.performBinding("decrease_font_size:1")
    case .resetFontSize: surface?.performBinding("reset_font_size")
    case .find: showSearch()
    case .scrollToTop: surface?.performBinding("scroll_to_top")
    case .scrollToBottom: surface?.performBinding("scroll_to_bottom")
    default: break
    }
  }
}
