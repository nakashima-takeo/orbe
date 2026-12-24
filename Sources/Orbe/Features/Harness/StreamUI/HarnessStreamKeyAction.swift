import AppKit

/// ハーネスストリーム画面の局所ショートカット分類。
/// `⌘⌥↑↓`・`⌘M`・`⌘V` は `performKeyEquivalent`、`⌥↑↓`・`⌃O`・`⌃S`・ページ／端移動キー・通常文字は `OrbeWindow.sendEvent`（非変換時）へ排他分離する。
enum HarnessStreamKeyAction: Equatable {
  case jumpPreviousTurn
  case jumpNextTurn
  case toggleExpandAllLogs
  /// 入力欄の文の保存、または Stash ポップオーバーの開閉。
  case stash
  case cyclePreviousSession
  case cycleNextSession
  case toggleModelPalette

  fileprivate static let relevantModifiers: NSEvent.ModifierFlags = [
    .command, .option, .control, .shift,
  ]
  private static let keyCodeC: UInt16 = 8
  private static let keyCodeV: UInt16 = 9
  private static let keyCodeM: UInt16 = 46
  private static let keyCodeO: UInt16 = 31
  private static let keyCodeS: UInt16 = 1
  private static let keyCodeReturn: UInt16 = 36
  private static let keyCodeTab: UInt16 = 48
  private static let keyCodeSpace: UInt16 = 49
  private static let keyCodeEscape: UInt16 = 53
  private static let keyCodeKeypadEnter: UInt16 = 76
  private static let keyCodeHome: UInt16 = 115
  private static let keyCodePageUp: UInt16 = 116
  private static let keyCodeEnd: UInt16 = 119
  private static let keyCodePageDown: UInt16 = 121
  private static let keyCodeLeftArrow: UInt16 = 123
  private static let keyCodeRightArrow: UInt16 = 124
  private static let keyCodeDownArrow: UInt16 = 125
  private static let keyCodeUpArrow: UInt16 = 126

  /// `HarnessTabHostView.performKeyEquivalent` が受理するアクション（`⌘⌥↑↓` と `⌘M`）。
  /// `⌘M` の物理キー判定は文字が空のときに限る（`⌘` 併用で別文字を返す配列の誤判定を防ぐ）。
  static func keyEquivalent(for event: NSEvent) -> HarnessStreamKeyAction? {
    let modifiers = event.modifierFlags.intersection(relevantModifiers)
    if modifiers == .command {
      let char = event.charactersIgnoringModifiers?.lowercased()
      if char == "m" || ((char ?? "").isEmpty && event.keyCode == keyCodeM) {
        return .toggleModelPalette
      }
      return nil
    }
    guard modifiers == [.command, .option] else { return nil }
    switch arrowDirection(for: event) {
    case .previous: return .cyclePreviousSession
    case .next: return .cycleNextSession
    case nil: return nil
    }
  }

  /// `OrbeWindow.sendEvent` の非変換時 `.keyDown` が受理するアクション（`⌥↑↓`・`⌃O`・`⌃S` のみ）。
  static func localKeyDown(for event: NSEvent) -> HarnessStreamKeyAction? {
    let modifiers = event.modifierFlags.intersection(relevantModifiers)
    if modifiers == .option {
      switch arrowDirection(for: event) {
      case .previous: return .jumpPreviousTurn
      case .next: return .jumpNextTurn
      case nil: return nil
      }
    }
    if modifiers == .control {
      let char = event.charactersIgnoringModifiers?.lowercased()
      if char == "o" || char == "\u{0f}" || ((char ?? "").isEmpty && event.keyCode == keyCodeO) {
        return .toggleExpandAllLogs
      }
      if char == "s" || char == "\u{13}" || ((char ?? "").isEmpty && event.keyCode == keyCodeS) {
        return .stash
      }
    }
    return nil
  }

  /// 両経路の和集合判定（テストおよび入力欄統合の直接呼び出し用）。
  static func action(for event: NSEvent) -> HarnessStreamKeyAction? {
    keyEquivalent(for: event) ?? localKeyDown(for: event)
  }

  private static func arrowDirection(for event: NSEvent) -> HarnessTurnDirection? {
    if let special = event.specialKey {
      switch special {
      case .upArrow: return .previous
      case .downArrow: return .next
      default: return nil
      }
    }
    guard (event.charactersIgnoringModifiers ?? "").isEmpty else { return nil }
    if event.keyCode == keyCodeUpArrow { return .previous }
    if event.keyCode == keyCodeDownArrow { return .next }
    return nil
  }

  /// 無修飾のページ／端移動キー（`Fn+↑↓←→` を含む）。
  static func scrollKey(for event: NSEvent) -> HarnessStreamScrollKey? {
    guard event.modifierFlags.isDisjoint(with: relevantModifiers) else { return nil }
    if let special = event.specialKey {
      switch special {
      case .pageUp: return .pageUp
      case .pageDown: return .pageDown
      case .home: return .home
      case .end: return .end
      default: return nil
      }
    }
    guard (event.charactersIgnoringModifiers ?? "").isEmpty else { return nil }
    switch event.keyCode {
    case keyCodePageUp: return .pageUp
    case keyCodePageDown: return .pageDown
    case keyCodeHome: return .home
    case keyCodeEnd: return .end
    default: return nil
    }
  }

  static func isPasteKeyEquivalent(_ event: NSEvent) -> Bool {
    guard event.modifierFlags.intersection(relevantModifiers) == .command else { return false }
    let char = event.charactersIgnoringModifiers?.lowercased() ?? ""
    return char == "v" || (char.isEmpty && event.keyCode == keyCodeV)
  }

  /// 文字入力を始める打鍵か。文字が空のキーは、`⌥` を併用するアクセント合成だけを含め、`英数`・`かな` などは除く。
  static func isTypingTrigger(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .control]) else {
      return false
    }
    if let characters = event.characters, !characters.isEmpty {
      return containsPrintableCharacter(characters)
    }
    return event.modifierFlags.contains(.option)
      && containsPrintableCharacter(event.charactersIgnoringModifiers ?? "")
  }

  /// 制御文字と、AppKit が機能キーに割り当てる私用領域を除いた文字を含むか。
  private static func containsPrintableCharacter(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      scalar.value >= 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
    }
  }

  /// 主窓 `onKeyDown` 単一関門で裁定する制御キー（`Esc`・`⌃C`・`Tab`・`⇧Tab`）。
  static func localControlKey(for event: NSEvent) -> HarnessLocalControlKey? {
    let modifiers = event.modifierFlags.intersection(relevantModifiers)
    let raw = event.charactersIgnoringModifiers ?? ""
    if modifiers.isEmpty {
      if raw == "\u{1b}" || (raw.isEmpty && event.keyCode == keyCodeEscape) {
        return .escape
      }
      if event.specialKey == .tab || raw == "\t" || (raw.isEmpty && event.keyCode == keyCodeTab) {
        return .tab
      }
      return nil
    }
    if modifiers == .shift {
      if event.specialKey == .backTab || event.specialKey == .tab || raw == "\u{19}"
        || raw == "\t" || (raw.isEmpty && event.keyCode == keyCodeTab)
      {
        return .backtab
      }
      return nil
    }
    if modifiers == .control {
      let lower = raw.lowercased()
      if lower == "c" || raw == "\u{03}" || (raw.isEmpty && event.keyCode == keyCodeC) {
        return .controlC
      }
    }
    return nil
  }

  /// 検索欄の `Enter`（次）と `⇧Enter`（前）。
  static func searchStep(for event: NSEvent) -> HarnessTurnDirection? {
    let modifiers = event.modifierFlags.intersection(relevantModifiers)
    guard modifiers.isEmpty || modifiers == .shift else { return nil }
    let raw = event.charactersIgnoringModifiers ?? ""
    guard
      event.specialKey == .carriageReturn || event.specialKey == .enter
        || (raw.isEmpty && [keyCodeReturn, keyCodeKeypadEnter].contains(event.keyCode))
    else { return nil }
    return modifiers == .shift ? .previous : .next
  }

  /// 確認・許可ドック非テキスト域（`firstResponder === dockFocusView`）で受理する操作キー。
  static func dockKey(for event: NSEvent) -> HarnessDockKey? {
    let modifiers = event.modifierFlags.intersection(relevantModifiers)
    guard modifiers.isEmpty else { return nil }
    let raw = event.charactersIgnoringModifiers ?? ""
    if let special = event.specialKey {
      switch special {
      case .upArrow: return .up
      case .downArrow: return .down
      case .leftArrow: return .left
      case .rightArrow: return .right
      case .carriageReturn, .enter: return .confirm
      default: break
      }
    }
    if raw == "\r" || raw == "\n" || raw == "\u{03}" { return .confirm }
    if raw == " " { return .space }
    if raw.count == 1, let scalar = raw.unicodeScalars.first,
      scalar.value >= 49, scalar.value <= 57
    {
      return .digit(Int(scalar.value - 49))
    }
    guard raw.isEmpty else { return nil }
    switch event.keyCode {
    case keyCodeUpArrow: return .up
    case keyCodeDownArrow: return .down
    case keyCodeLeftArrow: return .left
    case keyCodeRightArrow: return .right
    case keyCodeSpace: return .space
    case keyCodeReturn, keyCodeKeypadEnter: return .confirm
    default: return nil
    }
  }
}

enum HarnessStreamScrollKey: Equatable {
  case pageUp
  case pageDown
  case home
  case end
}

enum HarnessLocalControlKey: Equatable {
  case escape
  case controlC
  case tab
  case backtab
}

/// モデルポップオーバー表示中のみ `ChromeHostingView.performKeyEquivalent` が受理するキー。
enum HarnessModelPopoverKeyAction: Equatable {
  case dismiss
  case fetchModels

  private static let keyCodeR: UInt16 = 15

  static func action(for event: NSEvent) -> HarnessModelPopoverKeyAction? {
    if HarnessStreamKeyAction.keyEquivalent(for: event) == .toggleModelPalette {
      return .dismiss
    }
    let modifiers = event.modifierFlags.intersection(HarnessStreamKeyAction.relevantModifiers)
    guard modifiers == .command else { return nil }
    let char = event.charactersIgnoringModifiers?.lowercased()
    if char == "r" || ((char ?? "").isEmpty && event.keyCode == keyCodeR) {
      return .fetchModels
    }
    return nil
  }
}

enum HarnessDockKey: Equatable {
  case up
  case down
  case left
  case right
  case space
  case confirm
  case digit(Int)

  var ignoresRepeat: Bool {
    switch self {
    case .confirm, .space, .digit: true
    case .up, .down, .left, .right: false
    }
  }
}
