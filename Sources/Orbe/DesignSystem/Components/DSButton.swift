import SwiftUI

struct DSPrimaryButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    PrimaryBody(configuration: configuration)
  }

  struct PrimaryBody: View {
    let configuration: Configuration
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
      configuration.label
        .font(Font.theme.caption.weight(.semibold))
        .foregroundStyle(Color.theme.onAccent)
        .padding(.horizontal, Theme.Space.bar)
        .padding(.vertical, 7)
        .background(
          RoundedRectangle(cornerRadius: Theme.Radius.md)
            .fill(Color.theme.accentPrimary)
            .brightness(hovering ? 0.08 : 0)
        )
        .opacity(
          isEnabled ? (configuration.isPressed ? Theme.Opacity.pressed : 1) : Theme.Opacity.disabled
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
  }
}

struct DSSecondaryButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    SecondaryBody(configuration: configuration)
  }

  struct SecondaryBody: View {
    let configuration: Configuration
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
      configuration.label
        .font(Font.theme.caption.weight(.medium))
        .foregroundStyle(Color.theme.accentPrimary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(
          RoundedRectangle(cornerRadius: Theme.Radius.md)
            .fill(hovering ? Color.theme.hoverFill : Color.clear)
        )
        .overlay(
          RoundedRectangle(cornerRadius: Theme.Radius.md)
            .strokeBorder(
              hovering ? Color.theme.accentPrimary : Color.theme.surface1,
              lineWidth: Theme.Stroke.hairline)
        )
        .opacity(
          isEnabled ? (configuration.isPressed ? Theme.Opacity.pressed : 1) : Theme.Opacity.disabled
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
  }
}

#Preview("Buttons") {
  VStack(alignment: .leading, spacing: Theme.Space.bar) {
    HStack(spacing: Theme.Space.beat) {
      Button("作成") {}.buttonStyle(DSPrimaryButtonStyle())
      Button("作成") {}.buttonStyle(DSPrimaryButtonStyle()).disabled(true)
    }
    HStack(spacing: Theme.Space.beat) {
      Button("キャンセル") {}.buttonStyle(DSSecondaryButtonStyle())
      Button("再試行") {}.buttonStyle(DSSecondaryButtonStyle())
      Button("キャンセル") {}.buttonStyle(DSSecondaryButtonStyle()).disabled(true)
    }
  }
  .padding(Theme.Space.phrase)
  .background(Color.theme.bgBase)
}
