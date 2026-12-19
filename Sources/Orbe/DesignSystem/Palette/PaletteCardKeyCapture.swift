import SwiftUI

/// パレット内の focus 先。ちょうど 1 つに定まる（field＝入力欄 / card＝カード器）。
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
  /// `PaletteCard` が `customBody` へ届けるフォーカス確定トークン。
  /// `customBody` 側から `PaletteModel` を強参照せず循環参照を避けるため Environment で渡す。
  var paletteFocusToken: Int {
    get { self[PaletteFocusTokenKey.self] }
    set { self[PaletteFocusTokenKey.self] = newValue }
  }

  /// `SelectableRow` が `customContent` へ届ける選択状態。
  /// 行ビュー側から `PaletteModel` を強参照せず循環参照を避けるため Environment で渡す。
  var paletteRowSelected: Bool {
    get { self[PaletteRowSelectedKey.self] }
    set { self[PaletteRowSelectedKey.self] = newValue }
  }

  /// `SelectableRow` が `customContent` へ届けるホバー状態（行全体・外側余白込み）。
  var paletteRowHovered: Bool {
    get { self[PaletteRowHoveredKey.self] }
    set { self[PaletteRowHoveredKey.self] = newValue }
  }
}

/// カード器を常設の first responder 候補にして ↑↓←→/↵/esc を捕捉する祖先 modifier。
/// 入力欄ありモード（focus=.field）でも、キーは器（祖先）が先に受ける。入力欄に委ねるキー——←→（カーソル移動）と
/// ↵（IME 安全な onSubmit 確定）——は fieldVisible のとき `.ignored` を返し、入力欄へ渡す。
struct PaletteCardKeyCapture: ViewModifier {
  @Bindable var model: PaletteModel
  let focus: FocusState<PaletteFocus?>.Binding

  private var handlesCardKeys: Bool {
    !model.fieldVisible && (!model.isCustomBodyOnly || model.customBodyFocusesCard)
  }

  /// ⌥↑↓（非リピート）は行の並べ替えを先に試し、消費されなければ ⌘ 有無で先頭/末尾ジャンプと 1 行移動を分岐する。
  private func handleVerticalArrow(_ press: KeyPress) -> KeyPress.Result {
    guard !model.rows.isEmpty else { return .ignored }
    let input = KeyInput(press)
    let reorders = input.modifiers == [.option] && !input.isRepeat
    switch press.key {
    case .upArrow:
      if reorders, model.onOptionUp() { return .handled }
      if press.modifiers.contains(.command) { model.onJumpTop() } else { model.onUp() }
      return .handled
    case .downArrow:
      if reorders, model.onOptionDown() { return .handled }
      if press.modifiers.contains(.command) { model.onJumpBottom() } else { model.onDown() }
      return .handled
    default:
      return .ignored
    }
  }

  func body(content: Content) -> some View {
    content
      .focusable()
      .focusEffectDisabled()
      .focused(focus, equals: .card)
      // 矢印は単一の catch-all に集約し ⌘ 有無で先頭/末尾ジャンプと 1 行移動を分岐する。
      // 行リストを持たない面（customBody のみの入力欄等）では上下矢印を本文へ素通しする。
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
      // ⇥ / ⇧⇥ は受け手のあるモードだけが消費し、それ以外は .ignored で AppKit へ返す。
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
