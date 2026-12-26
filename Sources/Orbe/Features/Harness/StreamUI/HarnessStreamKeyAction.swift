import AppKit

enum HarnessStreamKeyAction: Equatable {
  case jumpPreviousTurn
  case jumpNextTurn
  case toggleExpandAllLogs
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

  private static func containsPrintableCharacter(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      scalar.value >= 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
    }
  }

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

enum HarnessModelPopoverKeyAction: Equatable {
  case dismiss
  case fetchModels
  case openEfforts
  case closeEfforts

  private static let keyCodeR: UInt16 = 15

  static func action(for event: NSEvent) -> HarnessModelPopoverKeyAction? {
    if HarnessStreamKeyAction.keyEquivalent(for: event) == .toggleModelPalette {
      return .dismiss
    }
    let modifiers = event.modifierFlags.intersection(HarnessStreamKeyAction.relevantModifiers)
    if modifiers.isEmpty {
      return switch HarnessStreamKeyAction.dockKey(for: event) {
      case .right: .openEfforts
      case .left: .closeEfforts
      default: nil
      }
    }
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

  func movedButtonIndex(from current: Int?, count: Int) -> Int? {
    switch self {
    case .left, .up: current.map { ($0 - 1 + count) % count } ?? (count - 1)
    case .right, .down: current.map { ($0 + 1) % count } ?? 0
    case .digit(let index): index < count ? index : current
    case .space, .confirm: current
    }
  }
}
