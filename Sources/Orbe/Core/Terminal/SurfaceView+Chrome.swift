import AppKit

extension SurfaceView {
  func perform(_ action: ChromeAction) {
    if let command = action.windowCommand {
      tab?.requestWindowCommand(command)
      return
    }
    switch action {
    case .increaseFontSize: surfaceBinding("increase_font_size:1")
    case .decreaseFontSize: surfaceBinding("decrease_font_size:1")
    case .resetFontSize: surfaceBinding("reset_font_size")
    case .find: showSearch()
    case .scrollToTop: surfaceBinding("scroll_to_top")
    case .scrollToBottom: surfaceBinding("scroll_to_bottom")
    default: break
    }
  }
}
