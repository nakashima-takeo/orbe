import SwiftUI

/// ビュー内ポップオーバーおよびビュー内ダイアログで共有するフォーム・行・ボタン部品。
struct BrowserPopoverProfileOptionRow: View {
  let profile: BrowserProfile
  let isSelected: Bool
  let action: () -> Void
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      Circle()
        .fill(profile.color.themeColor)
        .frame(width: Theme.Layout.browserSidebarDot, height: Theme.Layout.browserSidebarDot)
      fontResolver.text(profile.name, base: Theme.Typography.browserSidebarTab)
        .font(Font.theme.browserSidebarTab)
        .foregroundStyle(isSelected ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
      if !profile.mcpAllowed {
        BrowserGlyphView(glyph: BrowserGlyphs.lock, size: 10, color: Color.theme.textMuted)
      }
      Spacer(minLength: 0)
      if isSelected {
        BrowserGlyphView(glyph: BrowserGlyphs.check, size: 12, color: Color.theme.accentBright)
      }
    }
    .padding(.horizontal, Theme.Space.step)
    .frame(height: 28)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(isSelected ? Color.theme.selectionFill : Color.theme.surfaceInk.opacity(0.04))
    )
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
  }
}

/// ポップオーバー用トグルスイッチ（幅 34×高さ 19pt）。
struct BrowserTogglePill: View {
  let isOn: Bool

  var body: some View {
    ZStack(alignment: isOn ? .trailing : .leading) {
      Capsule()
        .fill(
          isOn
            ? Color.theme.accentPrimary
            : Color.theme.surfaceInk.opacity(Theme.Opacity.browserToggleOff))
      Circle()
        .fill(Color.white)
        .frame(width: Theme.Layout.browserToggleKnob, height: Theme.Layout.browserToggleKnob)
        .padding(2)
    }
    .frame(width: Theme.Layout.browserToggleWidth, height: Theme.Layout.browserToggleHeight)
    .animation(.easeOut(duration: Theme.Motion.quick), value: isOn)
  }
}

/// ポップオーバー内のラベル付きテキスト入力ボックス（`BrowserInlineTextField` 共有）。
struct BrowserPopoverTextFieldBox: View {
  let label: String
  @Binding var text: String
  let placeholder: String
  let focusToken: Int
  let canFocus: () -> Bool
  let onCommit: (String) -> Bool
  let onCancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      Text(label)
        .font(Font.theme.browserPopoverSection)
        .foregroundStyle(Color.theme.textMuted)
      BrowserInlineTextField(
        text: $text,
        placeholder: placeholder,
        font: Theme.Typography.browserSidebarTab,
        focusToken: focusToken,
        selectAllOnFocus: true,
        canFocus: canFocus,
        onCommit: onCommit,
        onCancel: onCancel
      )
      .padding(.horizontal, Theme.Space.step)
      .frame(height: 30)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.row)
          .fill(Color.theme.surfaceInk.opacity(Theme.Opacity.browserURLFill))
      )
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.row)
          .strokeBorder(
            Color.theme.surfaceInk.opacity(Theme.Opacity.browserURLBorder),
            lineWidth: Theme.Stroke.hairline)
      )
    }
  }
}

/// ポップオーバーのサブ画面見出し（戻るボタン＋タイトル）。
struct BrowserPopoverSubHeader: View {
  let title: String
  let backTooltip: String
  let onBack: () -> Void

  var body: some View {
    HStack(spacing: Theme.Space.note) {
      BrowserGlyphView(glyph: BrowserGlyphs.back, size: 13, color: Color.theme.textSecondary)
        .frame(width: 22, height: 22)
        .background(
          RoundedRectangle(cornerRadius: Theme.Radius.sm)
            .fill(Color.theme.surfaceInk.opacity(Theme.Opacity.browserSidebarPillFill))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onBack)
        .help(backTooltip)
      Text(title)
        .font(Font.theme.browserPopoverTitle)
        .foregroundStyle(Color.theme.textPrimary)
      Spacer(minLength: 0)
    }
  }
}

/// ポップオーバー内のアイコン付き操作行（作成・削除など）。
struct BrowserPopoverMenuRow: View {
  let glyph: BrowserGlyphs.Glyph
  let title: String
  var isDanger = false
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      BrowserGlyphView(
        glyph: glyph,
        size: 13,
        color: isDanger
          ? Color.theme.danger : (isHovered ? Color.theme.textPrimary : Color.theme.textMuted)
      )
      Text(title)
        .font(Font.theme.browserSidebarTab)
        .foregroundStyle(
          isDanger
            ? Color.theme.danger
            : (isHovered ? Color.theme.textPrimary : Color.theme.textSecondary)
        )
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 9)
    .frame(height: Theme.Layout.browserSidebarRow)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(hoverBackground)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture(perform: action)
  }

  private var hoverBackground: Color {
    guard isHovered else { return .clear }
    return isDanger ? Color.theme.danger.opacity(0.14) : Color.theme.selectionFill
  }
}

/// ポップオーバー・ビュー内ダイアログの汎用アクションボタン（主・副・危険の 3 態）。
struct BrowserPopoverActionButton: View {
  enum Style {
    case primary
    case secondary
    case danger
  }

  let title: String
  let style: Style
  var isEnabled = true
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Text(title)
      .font(style == .secondary ? Font.theme.browserSidebarAction : Font.theme.browserPopoverTitle)
      .foregroundStyle(foregroundColor)
      .padding(.horizontal, Theme.Space.beat)
      .frame(height: 28)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.row).fill(backgroundColor))
      .opacity(isEnabled ? 1 : Theme.Opacity.browserButtonDisabled)
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
      .onTapGesture {
        guard isEnabled else { return }
        action()
      }
  }

  private var foregroundColor: Color {
    switch style {
    case .primary: Color.theme.onAccent
    case .secondary: Color.theme.textPrimary
    case .danger: Color.theme.danger
    }
  }

  private var backgroundColor: Color {
    switch style {
    case .primary:
      Color.theme.accentPrimary.opacity(isHovered && isEnabled ? 0.9 : 1)
    case .secondary:
      Color.theme.surfaceInk.opacity(isHovered && isEnabled ? 0.12 : 0.07)
    case .danger:
      Color.theme.danger.opacity(isHovered && isEnabled ? 0.22 : 0.14)
    }
  }
}
