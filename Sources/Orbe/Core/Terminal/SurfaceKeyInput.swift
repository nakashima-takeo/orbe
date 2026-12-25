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
