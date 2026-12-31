import SwiftUI

struct NoticeBar: View {
  let text: String

  var body: some View {
    HStack(spacing: 10) {
      StatusGlyph(kind: .done, size: 14)
      Text(text)
        .textStyle(15, line: 22)
        .foregroundStyle(Palette.text)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.leading, 15)
    .padding(.trailing, 7)
    .frame(minHeight: 50)
    .background {
      RoundedRectangle(cornerRadius: 14, style: .circular)
        .fill(Palette.notice)
        .shadow(color: .black.opacity(0.45), radius: 14, y: 12)
    }
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .circular)
        .strokeBorder(Palette.line, lineWidth: 1)
    }
    .allowsHitTesting(false)
    .onAppear { AccessibilityNotification.Announcement(text).post() }
  }
}
