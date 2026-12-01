import SwiftUI

/// `⋯` メニューの表示倍率セグメントボタン・操作行・トグル行部品。
struct BrowserZoomSegmentButton<Content: View>: View {
  var minWidth: CGFloat = 26
  let isEnabled: Bool
  var dimsWhenDisabled = true
  let tooltip: String
  let action: () -> Void
  @ViewBuilder let content: () -> Content
  @State private var isHovered = false

  var body: some View {
    content()
      .frame(minWidth: minWidth, minHeight: 22, maxHeight: 22)
      .padding(.horizontal, 4)
      .background(
        RoundedRectangle(cornerRadius: 5)
          .fill(isHovered && isEnabled ? Color.theme.surfaceInk.opacity(0.10) : .clear)
      )
      .opacity(!isEnabled && dimsWhenDisabled ? Theme.Opacity.browserButtonDisabled : 1)
      .contentShape(Rectangle())
      .onHover { isHovered = $0 }
      .onTapGesture {
        guard isEnabled else { return }
        action()
      }
      .help(tooltip)
  }
}

struct BrowserMoreActionRow: View {
  let glyph: BrowserGlyphs.Glyph
  let title: String
  var subtitle: String?
  var badgeCount: Int?
  var shortcut: String?
  var isDanger = false
  let isEnabled: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: 9) {
      BrowserGlyphView(glyph: glyph, size: 13, color: iconColor)
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
          .font(Font.theme.browserSidebarTab)
          .foregroundStyle(titleColor)
          .lineLimit(1)
          .truncationMode(.tail)
        if let subtitle {
          Text(subtitle)
            .font(Font.theme.browserSidebarProfilePill)
            .foregroundStyle(Color.theme.textMuted)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: Theme.Space.tick)
      if let badgeCount {
        Text("\(badgeCount)")
          .font(Font.theme.browserConsoleBadge)
          .foregroundStyle(Color.theme.onAccent)
          .padding(.horizontal, 5)
          .frame(minWidth: 16, minHeight: 16)
          .background(Capsule().fill(Color.theme.accentPrimary))
      }
      if let shortcut {
        EditorKeyCap(content: .text(shortcut))
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, subtitle == nil ? 6 : 7)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(backgroundColor)
    )
    .opacity(isEnabled ? 1 : Theme.Opacity.browserButtonDisabled)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture {
      guard isEnabled else { return }
      action()
    }
  }

  private var iconColor: Color {
    if isDanger && isHovered && isEnabled { return Color.theme.danger }
    return isHovered && isEnabled ? Color.theme.textPrimary : Color.theme.textMuted
  }

  private var titleColor: Color {
    if isDanger && isHovered && isEnabled { return Color.theme.danger }
    return isHovered && isEnabled ? Color.theme.textPrimary : Color.theme.textSecondary
  }

  private var backgroundColor: Color {
    guard isHovered && isEnabled else { return .clear }
    return isDanger ? Color.theme.danger.opacity(0.14) : Color.theme.selectionFill
  }
}

struct BrowserMoreToggleRow: View {
  let glyph: BrowserGlyphs.Glyph
  let title: String
  let subtitle: String
  let isOn: Bool
  let isEnabled: Bool
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: 9) {
      BrowserGlyphView(
        glyph: glyph, size: 13,
        color: isHovered && isEnabled ? Color.theme.textPrimary : Color.theme.textMuted)
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
          .font(Font.theme.browserSidebarTab)
          .foregroundStyle(
            isHovered && isEnabled ? Color.theme.textPrimary : Color.theme.textSecondary
          )
          .lineLimit(1)
          .truncationMode(.tail)
        Text(subtitle)
          .font(Font.theme.browserSidebarProfilePill)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: Theme.Space.tick)
      BrowserTogglePill(isOn: isOn)
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(isHovered && isEnabled ? Color.theme.selectionFill : .clear)
    )
    .opacity(isEnabled ? 1 : Theme.Opacity.browserButtonDisabled)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture {
      guard isEnabled else { return }
      action()
    }
  }
}
