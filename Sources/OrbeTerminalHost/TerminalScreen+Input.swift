import GhosttyVt
import OrbeTerminalCore

extension TerminalScreen {
  private static let bracketedPaste = ghostty_mode_new(2004, false)

  func encoded(_ press: TerminalKeyPress) -> [UInt8] {
    var encoder: GhosttyKeyEncoder?
    var event: GhosttyKeyEvent?
    defer {
      ghostty_key_event_free(event)
      ghostty_key_encoder_free(encoder)
    }
    guard ghostty_key_encoder_new(nil, &encoder) == GHOSTTY_SUCCESS,
      ghostty_key_event_new(nil, &event) == GHOSTTY_SUCCESS
    else { return [] }
    // 端末の状態から設定すると、option を Alt として扱う指定は既定に戻る。
    ghostty_key_encoder_setopt_from_terminal(encoder, terminal)
    var optionAsAlt = GHOSTTY_OPTION_AS_ALT_TRUE
    ghostty_key_encoder_setopt(
      encoder, GHOSTTY_KEY_ENCODER_OPT_MACOS_OPTION_AS_ALT, &optionAsAlt)

    let typed = press.typedText
    ghostty_key_event_set_key(event, press.ghosttyKey)
    ghostty_key_event_set_mods(event, press.modifiers.ghosttyMods)
    ghostty_key_event_set_consumed_mods(event, typed.consumed.ghosttyMods)
    ghostty_key_event_set_unshifted_codepoint(event, press.unshiftedCodepoint)
    return Array(typed.text.utf8CString).withUnsafeBufferPointer { text in
      ghostty_key_event_set_utf8(event, text.baseAddress, text.count - 1)
      return [GHOSTTY_KEY_ACTION_PRESS, GHOSTTY_KEY_ACTION_RELEASE].flatMap { action in
        ghostty_key_event_set_action(event, action)
        return Self.sized { ghostty_key_encoder_encode(encoder, event, $0, $1, $2) }
      }
    }
  }

  func encoded(pasting text: [UInt8]) -> [UInt8] {
    guard !text.isEmpty else { return [] }
    var mode = GhosttyTerminalModeConfig(mode: Self.bracketedPaste, value: false)
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &mode)
    var text = text
    return text.withUnsafeMutableBytes { text in
      let text = text.bindMemory(to: CChar.self)
      return Self.sized {
        ghostty_paste_encode(text.baseAddress, text.count, mode.value, $0, $1, $2)
      }
    }
  }

  private static func sized(
    _ encode: (UnsafeMutablePointer<CChar>?, Int, UnsafeMutablePointer<Int>) -> GhosttyResult
  ) -> [UInt8] {
    var count = 0
    guard encode(nil, 0, &count) == GHOSTTY_OUT_OF_SPACE else { return [] }
    var bytes = [UInt8](repeating: 0, count: count)
    let result = bytes.withUnsafeMutableBytes {
      encode($0.bindMemory(to: CChar.self).baseAddress, $0.count, &count)
    }
    return result == GHOSTTY_SUCCESS ? bytes : []
  }
}

extension TerminalKeyPress {
  fileprivate var typedText: (text: String, consumed: Modifiers) {
    switch key {
    case .named(.space): return (" ", [])
    case .named: return ("", [])
    case .character(let character):
      let text = String(character)
      let upper = text.uppercased()
      guard modifiers.contains(.shift), upper.unicodeScalars.count == 1, upper != text else {
        return (text, [])
      }
      return (upper, .shift)
    }
  }

  fileprivate var unshiftedCodepoint: UInt32 {
    switch key {
    case .named(.space): 0x20
    case .named: 0
    case .character(let character): character.value
    }
  }

  fileprivate var ghosttyKey: GhosttyKey {
    guard case .named(let key) = key else { return GHOSTTY_KEY_UNIDENTIFIED }
    return switch key {
    case .enter: GHOSTTY_KEY_ENTER
    case .tab: GHOSTTY_KEY_TAB
    case .escape: GHOSTTY_KEY_ESCAPE
    case .space: GHOSTTY_KEY_SPACE
    case .backspace: GHOSTTY_KEY_BACKSPACE
    case .delete: GHOSTTY_KEY_DELETE
    case .up: GHOSTTY_KEY_ARROW_UP
    case .down: GHOSTTY_KEY_ARROW_DOWN
    case .left: GHOSTTY_KEY_ARROW_LEFT
    case .right: GHOSTTY_KEY_ARROW_RIGHT
    case .home: GHOSTTY_KEY_HOME
    case .end: GHOSTTY_KEY_END
    case .pageUp: GHOSTTY_KEY_PAGE_UP
    case .pageDown: GHOSTTY_KEY_PAGE_DOWN
    }
  }
}

extension TerminalKeyPress.Modifiers {
  fileprivate var ghosttyMods: GhosttyMods {
    let mods = [
      (Self.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL), (.alt, GHOSTTY_MODS_ALT),
      (.command, GHOSTTY_MODS_SUPER),
    ]
    return mods.reduce(0) { contains($1.0) ? $0 | GhosttyMods($1.1) : $0 }
  }
}
