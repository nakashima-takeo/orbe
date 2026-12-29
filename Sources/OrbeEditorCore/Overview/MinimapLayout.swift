import Foundation

public struct MinimapLayout: Equatable, Sendable {
  public static let lineHeight: CGFloat = 2

  public let lineCount: Int
  public let firstLine: CGFloat
  public let scrollLines: CGFloat
  public let sliderNeeded: Bool
  public let sliderTop: CGFloat
  public let sliderHeight: CGFloat
  public let linesPerSliderPoint: CGFloat
  public let lines: Range<Int>

  public var startLine: Int { lines.lowerBound }

  public init(
    lineCount: Int, firstLine: CGFloat, visibleLines: CGFloat, height: CGFloat,
    previous: MinimapLayout? = nil
  ) {
    let count = max(1, lineCount)
    let m = Self.lineHeight
    let lines = CGFloat(count)
    let fitting = Int(floor(max(0, height) / m))
    let sliderHeight = floor(visibleLines * m)
    let extraBottom = max(0, visibleLines - 1)
    let scrollLines = lines + extraBottom
    var maxSliderTop =
      extraBottom > 0
      ? (lines + extraBottom - visibleLines - 1) * m : max(0, lines * m - sliderHeight)
    maxSliderTop = min(height - sliderHeight, maxSliderTop)
    let scrollable = scrollLines - visibleLines
    let ratio = scrollable > 0 && maxSliderTop > 0 ? maxSliderTop / scrollable : 0
    self.lineCount = count
    self.firstLine = firstLine
    self.scrollLines = scrollLines
    self.sliderHeight = sliderHeight
    linesPerSliderPoint = ratio > 0 ? 1 / ratio : 0
    if CGFloat(fitting) >= scrollLines {
      sliderNeeded = maxSliderTop > 0
      sliderTop = firstLine * ratio
      self.lines = 0..<count
      return
    }
    let viewportStart = floor(firstLine)
    var start = max(0, Int(floor(viewportStart - firstLine * ratio / m)))
    if let previous, previous.scrollLines == scrollLines {
      if previous.firstLine > firstLine { start = min(start, previous.startLine) }
      if previous.firstLine < firstLine { start = max(start, previous.startLine) }
    }
    let end = min(count, start + fitting)
    sliderNeeded = true
    sliderTop = (firstLine - CGFloat(start)) * m
    self.lines = start..<max(start, end)
  }

  public static func width(
    remaining: CGFloat, charWidth: CGFloat, scrollbar: CGFloat, maxWidth: CGFloat
  ) -> CGFloat {
    min(maxWidth, max(0, floor((remaining - scrollbar - 2) / (charWidth + 1))) + 8)
  }

  public func y(ofLine line: Int) -> CGFloat { CGFloat(line - startLine) * Self.lineHeight }

  public func sliderContains(y: CGFloat) -> Bool {
    sliderNeeded && y >= sliderTop && y < sliderTop + sliderHeight
  }

  public func firstLine(afterDragging delta: CGFloat) -> CGFloat {
    firstLine + delta * linesPerSliderPoint
  }

  public func line(atY y: CGFloat) -> Int {
    min(lineCount - 1, max(0, Int(floor(y / Self.lineHeight)) + startLine))
  }
}
