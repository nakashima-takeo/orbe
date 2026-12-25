import AppKit

struct RowColors {
  let primary: CGColor
  let secondary: CGColor
  let muted: CGColor
  let text: CGColor
  let tertiary: CGColor
  let selection: CGColor
  let menuTarget: CGColor

  @MainActor private static let resolved = PerAppearance { RowColors() }

  @MainActor static func of(_ appearance: NSAppearance) -> RowColors { resolved(appearance) }

  private init() {
    primary = Theme.Color.textPrimary.cgColor
    secondary = Theme.Color.textSecondary.cgColor
    muted = Theme.Color.editorMuted.cgColor
    text = Theme.Color.editorText.cgColor
    tertiary = Theme.Color.editorTertiary.cgColor
    selection = Theme.Color.editorListSelection.cgColor
    menuTarget = Theme.Color.accentPrimary.cgColor
  }
}

@MainActor
final class PerAppearance<Value> {
  private let make: () -> Value
  private var values: [Bool: Value] = [:]

  init(_ make: @escaping () -> Value) {
    self.make = make
  }

  func callAsFunction(_ appearance: NSAppearance) -> Value {
    let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    if let value = values[dark] { return value }
    var value: Value?
    appearance.performAsCurrentDrawingAppearance { value = make() }
    values[dark] = value
    return value!
  }
}
