import SwiftUI

struct HarnessModelPairView: View {
  let parts: HarnessModelPairParts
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
      if let effort = parts.effort {
        Text(verbatim: "·")
          .font(Font(font as CTFont))
          .foregroundStyle(modelColor)
          .fixedSize()
        HarnessSearchableText(string: effort)
          .harnessSearchPart(.effort)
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
