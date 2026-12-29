import GhosttyKit

struct SurfaceKeyInput: Equatable {
  static let noKeycode: UInt32 = .max

  let keycode: UInt32
  let text: String?
  let unshiftedCodepoint: UInt32
  let mods: ghostty_input_mods_e
  let consumedMods: ghostty_input_mods_e

  static func committedText(_ text: String) -> SurfaceKeyInput {
    SurfaceKeyInput(
      keycode: noKeycode, text: text, unshiftedCodepoint: 0, mods: GHOSTTY_MODS_NONE,
      consumedMods: GHOSTTY_MODS_NONE)
  }

  static func textCarriesToKey(_ text: String) -> Bool {
    guard let first = text.utf8.first else { return false }
    return first >= 0x20 && first != 0x7F
  }
}

extension SurfaceView {
  func sendKeyInput(_ input: SurfaceKeyInput, action: ghostty_input_action_e, composing: Bool) {
    guard let surface = surfacePtr else { return }
    var key = ghostty_input_key_s()
    key.action = action
    key.mods = input.mods
    key.consumed_mods = input.consumedMods
    key.keycode = input.keycode
    key.unshifted_codepoint = input.unshiftedCodepoint
    key.composing = composing
    if let text = input.text, SurfaceKeyInput.textCarriesToKey(text) {
      text.withCString { tptr in
        key.text = tptr
        _ = ghostty_surface_key(surface, key)
      }
    } else {
      key.text = nil
      _ = ghostty_surface_key(surface, key)
    }
  }
}
