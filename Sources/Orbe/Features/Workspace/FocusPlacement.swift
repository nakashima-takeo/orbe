import SwiftUI

struct FocusPlacement<Field: Hashable> {
  let order: [Field]
  private var pending: Field?
  private var selections: [Field: TextSelection] = [:]

  init(order: [Field]) { self.order = order }

  subscript(selection field: Field) -> TextSelection? {
    get { selections[field] }
    set { selections[field] = newValue }
  }

  mutating func place(
    _ field: Field, focus: FocusState<Field?>.Binding, caretAtEnd: (Field) -> String?
  ) {
    if focus.wrappedValue == field {
      declare(field, caretAtEnd: caretAtEnd)
    } else {
      pending = field
      focus.wrappedValue = field
    }
  }

  mutating func cycle(
    forward: Bool, focus: FocusState<Field?>.Binding, caretAtEnd: (Field) -> String?
  ) {
    guard let current = focus.wrappedValue, let index = order.firstIndex(of: current) else {
      return
    }
    let next = order[(index + (forward ? 1 : order.count - 1)) % order.count]
    place(next, focus: focus, caretAtEnd: caretAtEnd)
  }

  mutating func focusDidChange(to field: Field?, caretAtEnd: (Field) -> String?) {
    defer { pending = nil }
    guard let field, field == pending else { return }
    declare(field, caretAtEnd: caretAtEnd)
  }

  private mutating func declare(_ field: Field, caretAtEnd: (Field) -> String?) {
    guard let text = caretAtEnd(field) else { return }
    selections[field] = TextSelection(insertionPoint: text.endIndex)
  }
}
