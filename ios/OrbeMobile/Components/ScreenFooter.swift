import SwiftUI

struct ScreenFooter<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    content
      .frame(maxWidth: .infinity)
      .padding(.top, 15)
      .padding(.horizontal, 18)
      .overlay(alignment: .top) { SeparatorLine() }
  }
}

struct SeparatorLine: View {
  var body: some View {
    Palette.line.frame(height: 1)
  }
}

struct FailureLine: View {
  let text: String

  var body: some View {
    HStack(spacing: 10) {
      Icon(.warning, size: 18, color: Palette.danger)
      Text(text)
        .textStyle(15, line: 22)
        .foregroundStyle(Palette.danger)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 4)
    .padding(.bottom, 12)
    .onAppear { AccessibilityNotification.Announcement(text).post() }
  }
}
