import SwiftUI

/// カード直結ポップオーバーで共通のキー受け口（器を常設の focus 先にして ↑↓・⌘↑↓・↵・→・esc・⇥ を受ける）。
/// 検索欄を持つ面では ↵ を入力欄の確定（IME 変換確定では発火しない `onSubmit`）へ委ね、←→ は欄のカーソル移動に残す。
/// 祖先のキー受けには内側の欄より先にキーが届くため、複数行の欄で編集している間は ⇥ 以外をすべて欄へ通す。
struct HarnessPopoverKeyCapture: ViewModifier {
  let hasField: Bool
  let isEditing: Bool
  let onMove: (Int) -> Void
  let onJump: (Int) -> Void
  let onActivate: () -> Void
  let onForward: (() -> Void)?
  let onEscape: () -> Void

  func body(content: Content) -> some View {
    content
      .onKeyPress { press in
        guard !isEditing else { return .ignored }
        switch press.key {
        case .upArrow:
          if press.modifiers.contains(.command) { onJump(-1) } else { onMove(-1) }
          return .handled
        case .downArrow:
          if press.modifiers.contains(.command) { onJump(1) } else { onMove(1) }
          return .handled
        case .rightArrow:
          guard let onForward else { return .ignored }
          onForward()
          return .handled
        default:
          return .ignored
        }
      }
      .onKeyPress(keys: [.return]) { press in
        guard !hasField, !isEditing else { return .ignored }
        if KeyInput(press).isRepeat { return .handled }
        onActivate()
        return .handled
      }
      // 焦点がポップオーバーの外へ抜けないよう ⇥ / ⇧⇥ は何もせず消費する。
      .onKeyPress(keys: [.tab]) { _ in .handled }
      .onKeyPress(.backtab) { .handled }
      .onKeyPress(.escape) {
        guard !isEditing else { return .ignored }
        onEscape()
        return .handled
      }
  }
}

/// 行の地（選択中は `selectionFill`、無効行は薄く）。
struct HarnessPopoverRowBackground: ViewModifier {
  let isSelected: Bool
  let isEnabled: Bool

  func body(content: Content) -> some View {
    content
      .background(
        RoundedRectangle(cornerRadius: Theme.Layout.harnessPopoverRowRadius, style: .continuous)
          .fill(isSelected && isEnabled ? Color.theme.selectionFill : .clear)
      )
      .opacity(isEnabled ? 1 : Theme.Opacity.harnessPopoverRowDisabled)
      .contentShape(Rectangle())
  }
}

/// 行頭のチェック印の枠（現在選択中のときだけ印を描き、無いときも幅を保つ）。
struct HarnessPopoverCheckSlot: View {
  let isChecked: Bool

  var body: some View {
    ZStack {
      if isChecked {
        MarkGlyph(
          kind: .success, width: Theme.Layout.harnessPopoverCheckGlyph,
          color: Color.theme.accentBright)
      }
    }
    .frame(width: Theme.Layout.harnessPopoverCheckWidth)
  }
}

/// 一覧の上に出す 1 行の状態（優先順: 失敗 ＞ 切替中 ＞ 切替不可）。
enum HarnessPopoverStatus: Equatable {
  case failure(String)
  case submitting(String)
  case blocked(String)
}

/// 一覧の上に出す 1 行の状態帯（失敗は赤、切替中はスピナー、切替不可は黄）。
struct HarnessPopoverStatusBand: View {
  let status: HarnessPopoverStatus

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.note) {
      switch status {
      case .failure:
        MarkGlyph(kind: .warning, width: 11, color: Color.theme.danger)
      case .submitting:
        StatusGlyphView(kind: .working, size: 10)
      case .blocked:
        MarkGlyph(kind: .warning, width: 11, color: Color.theme.stateWaiting)
      }
      Text(message)
        .font(Font.theme.harnessPopoverRowSub)
        .foregroundStyle(foreground)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, Theme.Layout.harnessPopoverSearchPadX)
    .padding(.vertical, Theme.Layout.harnessPopoverBandPadY)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Color.theme.surface1).frame(height: Theme.Stroke.hairline)
    }
  }

  private var message: String {
    switch status {
    case .failure(let text), .submitting(let text), .blocked(let text): text
    }
  }

  private var foreground: Color {
    switch status {
    case .failure: Color.theme.danger
    case .submitting: Color.theme.textMuted
    case .blocked: Color.theme.stateWaiting
    }
  }
}

extension View {
  func harnessPopoverKeyCapture(
    hasField: Bool,
    isEditing: Bool = false,
    onMove: @escaping (Int) -> Void,
    onJump: @escaping (Int) -> Void,
    onActivate: @escaping () -> Void,
    onForward: (() -> Void)? = nil,
    onEscape: @escaping () -> Void
  ) -> some View {
    modifier(
      HarnessPopoverKeyCapture(
        hasField: hasField, isEditing: isEditing, onMove: onMove, onJump: onJump,
        onActivate: onActivate, onForward: onForward, onEscape: onEscape))
  }

  func harnessPopoverRowBackground(isSelected: Bool, isEnabled: Bool = true) -> some View {
    modifier(HarnessPopoverRowBackground(isSelected: isSelected, isEnabled: isEnabled))
  }
}
