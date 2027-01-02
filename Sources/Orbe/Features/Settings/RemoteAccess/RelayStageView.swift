import SwiftUI

struct RelayStageView: View {
  private static let glyphSize: CGFloat = 12

  let sentences: [String]

  var body: some View {
    HStack(alignment: .top, spacing: Theme.Space.step) {
      StatusGlyphView(kind: .working, size: Self.glyphSize)
      VStack(alignment: .leading, spacing: Theme.Space.tick) {
        ForEach(Array(sentences.enumerated()), id: \.offset) { index, sentence in
          Text(sentence)
            .font(Font.theme.bodySmall)
            .lineSpacing(3)
            .foregroundStyle(index == 0 ? Color.theme.textPrimary : Color.theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
