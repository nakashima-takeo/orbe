import SwiftUI

extension ClosedAgentMatch {
  func highlighted(
    _ text: String, base: NSFont, resolver: ChromeFontResolver
  ) -> AttributedString {
    var out = AttributedString()
    var cursor = text.startIndex
    for hit in ranges(in: text) {
      out += resolver.attributed(String(text[cursor..<hit.lowerBound]), base: base)
      var emphasized = resolver.attributed(String(text[hit]), base: base)
      emphasized.foregroundColor = Color.theme.accentBright
      for run in emphasized.runs where run.font == nil {
        emphasized[run.range].font = Font(Self.bold(base) as CTFont)
      }
      out += emphasized
      cursor = hit.upperBound
    }
    return out + resolver.attributed(String(text[cursor...]), base: base)
  }

  static func bold(_ font: NSFont) -> NSFont {
    NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.bold), size: font.pointSize) ?? font
  }
}

struct ClosedAgentMatchedText: View {
  let text: String
  let match: ClosedAgentMatch?
  let font: NSFont

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    content.font(Font(font as CTFont))
  }

  private var content: Text {
    guard let match, match.matches(text) else { return fontResolver.text(text, base: font) }
    return Text(match.highlighted(text, base: font, resolver: fontResolver))
  }
}

struct ClosedAgentMatchedLine: View {
  let text: String
  let match: ClosedAgentMatch?
  let font: NSFont

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    if let match, match.matches(text) {
      ViewThatFits(in: .horizontal) {
        line(text, showing: match)
        ForEach(ClosedAgentMatch.leadingContexts, id: \.self) { leadingContext in
          line(match.excerpt(of: text, leadingContext: leadingContext), showing: match)
        }
      }
    } else {
      line(text)
    }
  }

  private func line(_ text: String, showing match: ClosedAgentMatch) -> some View {
    line(text).frame(idealWidth: match.firstRange(in: text).map { widthToShow($0, in: text) })
  }

  private func line(_ text: String) -> some View {
    ClosedAgentMatchedText(text: text, match: match, font: font).lineLimit(1)
  }

  private func widthToShow(_ hit: Range<String.Index>, in text: String) -> CGFloat {
    let shown = text[..<hit.upperBound] + (hit.upperBound < text.endIndex ? "…" : "")
    return fontResolver.width(String(shown), base: ClosedAgentMatch.bold(font))
  }
}
