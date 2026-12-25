enum Typing: Equatable, Sendable {
  case other, firstSpace, consecutiveSpace
}

enum UndoKind: Equatable, Sendable {
  case typing(Typing)
  case newline
  case deletingLeft
  case deletingRight
  case other
}

enum UndoCoalescing {
  static func resolve(_ kind: UndoKind, after previous: UndoKind?) -> UndoKind {
    guard kind == .typing(.firstSpace) else { return kind }
    switch previous {
    case .typing(.firstSpace)?, .typing(.consecutiveSpace)?: return .typing(.consecutiveSpace)
    default: return kind
    }
  }

  static func startsNewElement(
    after previous: UndoKind?, _ next: UndoKind, joinsLines: Bool
  ) -> Bool {
    guard let previous, previous != .other, next != .other, next != .newline else { return true }
    if joinsLines { return true }
    switch (previous, next) {
    case (.deletingLeft, .deletingLeft), (.deletingRight, .deletingRight):
      return false
    case (.typing(.firstSpace), .typing):
      return false
    case (.typing(let a), .typing(let b)):
      return group(a) != group(b)
    case (.newline, .typing(let b)):
      return group(b) != group(.other)
    default:
      return true
    }
  }

  private static func group(_ typing: Typing) -> Int {
    typing == .other ? 0 : 1
  }
}
