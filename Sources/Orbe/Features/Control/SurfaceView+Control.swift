import Foundation
import GhosttyKit

extension SurfaceView {
  func controlReadText(scrollback: Bool) -> String? {
    guard let surface = surfacePtr else { return nil }
    let tag = scrollback ? GHOSTTY_POINT_SCREEN : GHOSTTY_POINT_VIEWPORT
    let sel = ghostty_selection_s(
      top_left: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
      bottom_right: ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
      rectangle: false)
    var out = ghostty_text_s()
    guard ghostty_surface_read_text(surface, sel, &out) else { return nil }
    defer { ghostty_surface_free_text(surface, &out) }
    guard let ptr = out.text, out.text_len > 0 else { return "" }
    return String(
      bytes: UnsafeRawBufferPointer(start: ptr, count: Int(out.text_len)), encoding: .utf8) ?? ""
  }

  func controlSendKey(_ input: SurfaceKeyInput) {
    for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
      sendKeyInput(input, action: action, composing: false)
    }
  }
}
