import SwiftUI

struct ActionButtonStyle: ButtonStyle {
  let style: ActionStyle
  var minWidth: CGFloat?

  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .textStyle(style == .plain ? 15 : 16, line: 22, weight: weight)
      .foregroundStyle(ink.opacity(isEnabled || style == .primary ? 1 : 0.45))
      .multilineTextAlignment(.center)
      .padding(.vertical, 8)
      .padding(.horizontal, style == .plain ? 4 : 20)
      .frame(minWidth: minWidth, maxWidth: isWide ? .infinity : nil, minHeight: 48)
      .background(fill, in: .rect(cornerRadius: 13, style: .circular))
      .contentShape(.rect)
      .opacity(configuration.isPressed ? 0.7 : 1)
  }

  private var isWide: Bool { style != .plain && minWidth == nil }

  private var weight: TextWeight {
    switch style {
    case .primary: .semibold
    case .secondary, .destructive: .medium
    case .plain: .regular
    }
  }

  private var ink: Color {
    switch style {
    case .primary: Palette.onAccent
    case .secondary: Palette.text
    case .destructive: Palette.danger
    case .plain: Palette.textSecondary
    }
  }

  private var fill: Color {
    switch style {
    case .primary: Palette.accent.opacity(isEnabled ? 1 : 0.45)
    case .secondary, .destructive: Palette.field
    case .plain: .clear
    }
  }
}

extension View {
  func accessibilityExpanded(_ isExpanded: Bool) -> some View {
    accessibilityValue(isExpanded ? "展開" : "折りたたみ")
  }
}

struct RowButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .contentShape(.rect)
      .opacity(configuration.isPressed ? 0.7 : 1)
  }
}
