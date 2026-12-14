import SwiftUI

/// TopBar 右端に常設する設定歯車ボタン（20×20・フォーカス非奪取・固定ツールチップ）。
struct TopBarSettingsButton: View {
  let tooltip: String
  let windowIsMain: Bool
  let onTap: () -> Void
  @State private var hovering = false

  var body: some View {
    MarkGlyph(kind: .gear, width: 13, color: glyphColor)
      .frame(width: 20, height: 20)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.sm)
          .fill(hovering ? Color.theme.surfaceInk.opacity(0.08) : Color.clear)
      )
      .fixedSize()
      .contentShape(Rectangle())
      .onTapGesture { onTap() }
      .onHover { hovering = $0 }
      .help(tooltip)
      .accessibilityElement(children: .ignore)
      .accessibilityAddTraits(.isButton)
      .accessibilityLabel(tooltip)
      .accessibilityAction { onTap() }
  }

  private var glyphColor: Color {
    if hovering { return Color.theme.textPrimary }
    return windowIsMain ? Color.theme.textMuted : Color.theme.textMutedInactive
  }
}
