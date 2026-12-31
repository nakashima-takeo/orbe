import SwiftUI

extension View {
  func sending(_ isSending: Bool) -> some View {
    disabled(isSending)
      .overlay {
        if isSending {
          ProgressLine(text: "送信中")
            .fixedSize()
            .padding(.vertical, 9)
            .padding(.horizontal, 16)
            .background(Palette.notice, in: .capsule)
            .transition(.opacity.animation(.easeIn(duration: 0.15).delay(0.3)))
        }
      }
      .animation(.default, value: isSending)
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
