import AppKit

/// chrome キー（Keybindings が先取りした ChromeAction）を surface 操作・ウィンドウ操作へ振り分ける。
extension SurfaceView {
  /// セッション終了・切替時に `didSet` の通知を出さず `title` を空へ戻す。
  func clearTitleSilently() {
    suppressTitleNotification = true
    defer { suppressTitleNotification = false }
    title = ""
  }

  func perform(_ action: ChromeAction) {
    // window コマンドは単一ソース mapping で一本化（面の経路・window レベル経路が共有）。
    // availableWithoutTabs のコマンドは surface 在席時も root が先に消費するためここへは来ないが、
    // mapping は網羅ゆえ残す（window 経路優先・surface 経路はフォールバック定義）。
    if let command = action.windowCommand {
      tab?.requestWindowCommand(command)
      return
    }
    // 残りは surface ローカル操作。
    switch action {
    case .increaseFontSize: surfaceBinding("increase_font_size:1")
    case .decreaseFontSize: surfaceBinding("decrease_font_size:1")
    case .resetFontSize: surfaceBinding("reset_font_size")
    case .find: showSearch()
    case .scrollToTop: surfaceBinding("scroll_to_top")
    case .scrollToBottom: surfaceBinding("scroll_to_bottom")
    default: break  // window コマンドは上で処理済み
    }
  }
}
