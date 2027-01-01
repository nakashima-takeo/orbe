import SwiftUI

extension View {
  func sending(_ isSending: Bool) -> some View { modifier(SendingMark(isSending: isSending)) }
}

private struct SendingMark: ViewModifier {
  let isSending: Bool

  @State private var isShown = false

  func body(content: Content) -> some View {
    ZStack {
      content.opacity(isShown ? 0 : 1)
      if isShown { ProgressLine(text: "送信中").fixedSize() }
    }
    .task(id: isSending) {
      if isSending {
        guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
      }
      withAnimation(.easeIn(duration: 0.15)) { isShown = isSending }
    }
  }
}

struct ProgressLine: View {
  let text: String

  var body: some View {
    HStack(spacing: 9) {
      StatusGlyph(kind: .working, size: 14).accessibilityHidden(true)
      Text(text)
        .textStyle(14, line: 21)
        .foregroundStyle(Palette.textSecondary)
    }
    .accessibilityElement(children: .combine)
  }
}
