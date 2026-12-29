import SwiftUI

func workspaceFieldLabel(_ text: String) -> some View {
  Text(text)
    .font(Font.theme.chrome)
    .tracking(Theme.Typography.trackingLabel)
    .foregroundStyle(Color.theme.textMuted)
}

struct FieldChrome: ViewModifier {
  let focused: Bool

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, Theme.Space.beat)
      .padding(.vertical, 11)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.inputWash))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.md)
          .strokeBorder(
            focused ? Color.theme.accentPrimary.opacity(0.5) : Color.theme.inputBorder,
            lineWidth: Theme.Stroke.hairline)
      )
  }
}
