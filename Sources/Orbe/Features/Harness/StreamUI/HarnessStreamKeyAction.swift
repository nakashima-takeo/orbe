import AppKit

/// ハーネスストリーム画面の局所ショートカット分類。
/// `⌘⌥↑↓` は `performKeyEquivalent`、`⌥↑↓` と `⌃O` は `OrbeWindow.sendEvent`（非変換時）へ排他分離する。
enum HarnessStreamKeyAction: Equatable {
  case jumpPreviousTurn
  case jumpNextTurn
  case toggleExpandAllLogs
  case cyclePreviousSession
  case cycleNextSession

  private static let relevantModifiers: NSEvent.ModifierFlags = [
    .command, .option, .control, .shift,
  ]
  private static let keyCodeO: UInt16 = 31
  private static let keyCodeUpArrow: UInt16 = 126
  private static let keyCodeDownArrow: UInt16 = 125

  /// `HarnessTabHostView.performKeyEquivalent` が受理するアクション（`⌘⌥↑↓` のみ）。
  static func keyEquivalent(for event: NSEvent) -> HarnessStreamKeyAction? {
    let modifiers = event.modifierFlags.intersection(relevantModifiers)
    guard modifiers == [.command, .option] else { return nil }
    switch arrowDirection(for: event) {
    case .previous: return .cyclePreviousSession
    case .next: return .cycleNextSession
    case nil: return nil
    }
  }

  /// `OrbeWindow.sendEvent` の非変換時 `.keyDown` が受理するアクション（`⌥↑↓` と `⌃O` のみ）。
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
}
