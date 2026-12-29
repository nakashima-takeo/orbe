import AppKit
import CoreText

public final class ZoneTypeset: @unchecked Sendable {
  public struct Metrics: Sendable, Equatable {
    public let ascent: CGFloat
    public let descent: CGFloat
  }

  public let content: ZoneStyledText
  public let lines: [ZoneTextLayout.TypesetLine]
  public let metrics: [Metrics]
  public let rope: TextRope

  init(_ content: ZoneStyledText, lines: [ZoneTextLayout.TypesetLine]) {
    self.content = content
    self.lines = lines
    var end = 0
    let styles = content.styles
    let ends = styles.map { style -> Int in
      end += style.length
      return end
    }
    metrics = lines.map { line in
      var (index, upper) = (0, ends.count)
      while index < upper {
        let middle = (index + upper) / 2
        if line.range.location < ends[middle] { upper = middle } else { index = middle + 1 }
      }
      let font =
        styles.indices.contains(index)
        ? styles[index].font : (styles.last?.font ?? NSFont.systemFont(ofSize: 12) as CTFont)
      return Metrics(ascent: CTFontGetAscent(font), descent: CTFontGetDescent(font))
    }
    rope = TextRope(content.string)
  }
}
