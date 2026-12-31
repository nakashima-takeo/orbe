import SwiftUI

struct TabStateAction {
  let title: String
  var isDestructive = false
  var isFocusable = true
  let perform: () -> Void
}

struct TabStatePanel<Mark: View>: View {
  let title: String
  let detail: String
  let action: TabStateAction?
  @ViewBuilder let mark: Mark

  var body: some View {
    VStack(spacing: Theme.Space.beat) {
      mark
      Text(title)
        .font(Font.theme.harnessStateTitle)
        .foregroundStyle(Color.theme.textPrimary)
      if !detail.isEmpty {
        Text(verbatim: detail)
          .font(Font.theme.harnessStateBody)
          .lineSpacing(
            Theme.Typography.harnessStateBody.extraLeading(lineHeight: Theme.Typography.lineBody)
          )
          .foregroundStyle(Color.theme.textSecondary)
          .multilineTextAlignment(.center)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let action {
        if action.isFocusable { button(action) } else { button(action).focusable(false) }
      }
    }
    .padding(Theme.Space.phrase)
    .frame(maxWidth: Theme.Layout.harnessStatePanelMaxWidth)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func button(_ action: TabStateAction) -> StatusActionButton {
    StatusActionButton(
      title: action.title, isPrimary: !action.isDestructive,
      isDestructive: action.isDestructive, action: action.perform)
  }
}

struct StatusActionButton: View {
  let title: String
  let isPrimary: Bool
  var isDestructive = false
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Text(verbatim: title)
        .font(isPrimary ? Font.theme.harnessButtonPrimary : Font.theme.harnessButton)
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, Theme.Layout.harnessButtonPadX)
        .frame(height: Theme.Layout.harnessButtonHeight)
        .background(buttonBackground)
        .overlay(
          RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius)
            .stroke(
              isPrimary ? Color.clear : Color.theme.surface2,
              lineWidth: Theme.Stroke.hairline)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .fixedSize()
  }

  private var foregroundColor: Color {
    if isPrimary { return Color.theme.onAccent }
    return isDestructive ? Color.theme.danger : Color.theme.textPrimary
  }

  private var buttonBackground: Color {
    if isPrimary {
      return isHovered ? Color.theme.accentBright : Color.theme.accentPrimary
    }
    return isHovered ? Color.theme.hoverFill : Color.theme.bgSunken
  }
}
