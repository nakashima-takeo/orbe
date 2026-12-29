import SwiftUI

enum PaletteFocus { case field, card }

private struct PaletteFocusTokenKey: EnvironmentKey {
  static let defaultValue = 0
}

private struct PaletteRowSelectedKey: EnvironmentKey {
  static let defaultValue = false
}

private struct PaletteRowHoveredKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var paletteFocusToken: Int {
    get { self[PaletteFocusTokenKey.self] }
    set { self[PaletteFocusTokenKey.self] = newValue }
  }

  var paletteRowSelected: Bool {
    get { self[PaletteRowSelectedKey.self] }
    set { self[PaletteRowSelectedKey.self] = newValue }
  }

  var paletteRowHovered: Bool {
    get { self[PaletteRowHoveredKey.self] }
    set { self[PaletteRowHoveredKey.self] = newValue }
  }
}

struct PaletteCardKeyCapture: ViewModifier {
  @Bindable var model: PaletteModel
  let focus: FocusState<PaletteFocus?>.Binding

  private var handlesCardKeys: Bool {
    !model.fieldVisible && (!model.isCustomBodyOnly || model.customBodyFocusesCard)
  }

  private func handleVerticalArrow(_ press: KeyPress) -> KeyPress.Result {
    guard !model.rows.isEmpty else { return .ignored }
    let input = KeyInput(press)
    let up: Bool
    switch press.key {
    case .upArrow: up = true
    case .downArrow: up = false
    default: return .ignored
    }
    if input.modifiers == [.option], let reorder = up ? model.onOptionUp : model.onOptionDown {
      if input.isRepeat || reorder() { return .handled }
    }
    switch (up, input.modifiers.contains(.command)) {
    case (true, true): model.onJumpTop()
    case (true, false): model.onUp()
    case (false, true): model.onJumpBottom()
    case (false, false): model.onDown()
    }
    return .handled
  }

  func body(content: Content) -> some View {
    content
      .focusable()
      .focusEffectDisabled()
      .focused(focus, equals: .card)
      .onKeyPress { press in handleVerticalArrow(press) }
      .onKeyPress(.leftArrow) {
        guard handlesCardKeys else { return .ignored }
        model.onLeft()
        return .handled
      }
      .onKeyPress(keys: [.rightArrow]) { press in
        guard handlesCardKeys else { return .ignored }
        if KeyInput(press).isRepeat { return .handled }
        _ = model.onRight()
        return .handled
      }
      .onKeyPress(keys: [.return]) { press in
        guard handlesCardKeys else { return .ignored }
        if KeyInput(press).isRepeat { return .handled }
        model.onActivate()
        return .handled
      }
      .onKeyPress(keys: [.backspace]) { press in
        guard handlesCardKeys, KeyInput(press).modifiers.isEmpty else { return .ignored }
        if KeyInput(press).isRepeat { return .handled }
        model.onDelete()
        return .handled
      }
      .onKeyPress(keys: [.tab]) { press in
        (press.modifiers.contains(.shift) ? model.onBacktab() : model.onTab())
          ? .handled : .ignored
      }
      .onKeyPress(.backtab) { model.onBacktab() ? .handled : .ignored }
      .onKeyPress(.escape) {
        model.onEscape()
        return .handled
      }
  }
}
