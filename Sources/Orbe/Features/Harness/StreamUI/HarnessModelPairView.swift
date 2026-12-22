import SwiftUI

/// `gpt-5.4 (codex)` を 1 行で描く。幅が足りないときはモデル名だけを末尾省略し、`(cli)` は欠かさない。
struct HarnessModelPairView: View {
  let parts: HarnessModelPairParts
  /// モデル名の等幅フォント（`(cli)` はこれを一回り小さくして添える）。
  let font: NSFont
  let modelColor: Color
  let cliColor: Color

  var body: some View {
    HStack(spacing: Theme.Layout.harnessModelPairGap) {
      if let model = parts.namedModel {
        HarnessSearchableText(string: model)
          .harnessSearchPart(.model)
          .font(Font(font as CTFont))
          .foregroundStyle(modelColor)
          .lineLimit(1)
          .truncationMode(.tail)
        HarnessSearchableText(string: parts.cliLabel)
          .harnessSearchPart(.cli)
          .font(Font(cliFont as CTFont))
          .foregroundStyle(cliColor)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      } else {
        HarnessSearchableText(string: parts.cliLabel)
          .harnessSearchPart(.cli)
          .font(Font(font as CTFont))
          .foregroundStyle(modelColor)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(parts.plainText)
  }

  private var cliFont: NSFont {
    Self.cliFont(for: font)
  }

  static func cliFont(for font: NSFont) -> NSFont {
    NSFont(
      descriptor: font.fontDescriptor,
      size: font.pointSize * Theme.Typography.harnessModelPairCliScale) ?? font
  }
}
