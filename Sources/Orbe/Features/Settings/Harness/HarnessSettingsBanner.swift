import SwiftUI

/// ハーネス系設定サブパレット共通のエラー・警告バナー。
struct HarnessSettingsBanner: View {
  enum Style {
    case warning
    case danger
  }

  let style: Style
  let message: String

  var body: some View {
    HStack(alignment: .top, spacing: Theme.Space.step) {
      MarkGlyph(kind: glyphKind, width: 13, color: glyphColor)
        .padding(.top, 1)
      Text(message)
        .font(Font.theme.bodySmall)
        .lineSpacing(3)
        .foregroundStyle(textColor)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, Theme.Space.step)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(backgroundColor))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(borderColor, lineWidth: Theme.Stroke.hairline))
  }

  private var glyphKind: MarkGlyphKind {
    switch style {
    case .warning: .warning
    case .danger: .errorCircle
    }
  }

  private var glyphColor: Color {
    switch style {
    case .warning: Color.theme.stateWaiting
    case .danger: Color.theme.danger
    }
  }

  private var textColor: Color {
    switch style {
    case .warning: Color.theme.textPrimary
    case .danger: Color.theme.danger
    }
  }

  private var backgroundColor: Color {
    switch style {
    case .warning: Color.theme.tintWaiting
    case .danger: Color.theme.tintRed
    }
  }

  private var borderColor: Color {
    switch style {
    case .warning: Color.theme.stateWaiting.opacity(0.30)
    case .danger: Color.theme.danger.opacity(0.28)
    }
  }
}
