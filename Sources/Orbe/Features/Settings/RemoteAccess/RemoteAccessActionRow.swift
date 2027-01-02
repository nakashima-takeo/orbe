import SwiftUI

struct RemoteAccessActionRow: View {
  let title: String
  let note: String
  let isFailure: Bool
  let chevron: Bool

  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.paletteRowSelected) private var isSelected

  var body: some View {
    ViewThatFits(in: .horizontal) {
      titleLine {
        fontResolver.text(note, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(isFailure ? Color.theme.danger : Color.theme.textMuted)
          .lineLimit(1)
      }
      VStack(alignment: .leading, spacing: Theme.Space.tick) {
        titleLine { EmptyView() }
        Text(note)
          .font(Font.theme.bodySmall)
          .lineSpacing(3)
          .foregroundStyle(isFailure ? Color.theme.danger : Color.theme.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func titleLine(@ViewBuilder note: () -> some View) -> some View {
    HStack(spacing: Theme.Space.step) {
      fontResolver.text(title, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(isSelected ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
      note()
      Spacer(minLength: 0)
      if chevron {
        Text("›")
          .font(Font.theme.workspaceName)
          .foregroundStyle(Color.theme.textMuted)
      }
    }
  }
}

struct RemoteAccessPromptRow: View {
  let text: String

  var body: some View {
    Text(text)
      .font(Font.theme.bodySmall)
      .lineSpacing(3)
      .foregroundStyle(Color.theme.textPrimary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}
