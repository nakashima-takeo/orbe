import AppKit

struct TextLine {
  let line: CTLine
  let font: NSFont
  let truncation: CTLineTruncationType
  let width: CGFloat
  let ascent: CGFloat
  let height: CGFloat

  enum Glyphs {
    case plain
    case chrome(emoji: NSFont?)
  }

  init(
    _ text: String, _ font: NSFont, glyphs: Glyphs = .plain,
    truncating truncation: CTLineTruncationType = .end
  ) {
    let attributed =
      switch glyphs {
      case .plain:
        NSAttributedString(string: text, attributes: Self.drawing.merging([.font: font]) { $1 })
      case .chrome(let emoji):
        TitleGlyphs.nsAttributed(text, base: font, emoji: emoji, attributes: Self.drawing)
      }
    self.init(attributed: attributed, font: font, truncating: truncation)
  }

  init(
    attributed: NSAttributedString, font: NSFont,
    truncating truncation: CTLineTruncationType = .end
  ) {
    line = CTLineCreateWithAttributedString(attributed)
    self.font = font
    self.truncation = truncation
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var leading: CGFloat = 0
    width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
    self.ascent = ascent.rounded()
    height = self.ascent + descent.rounded(.up) + leading
  }

  static let contextColor = NSAttributedString.Key(
    kCTForegroundColorFromContextAttributeName as String)

  private static let drawing: [NSAttributedString.Key: Any] = [contextColor: true]

  @MainActor private static var ellipses: [NSFont: CTLine] = [:]

  @MainActor private static func ellipsis(_ font: NSFont) -> CTLine {
    if let line = ellipses[font] { return line }
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(string: "…", attributes: drawing.merging([.font: font]) { $1 }))
    ellipses[font] = line
    return line
  }

  @MainActor static func prepare(_ fonts: [NSFont]) {
    for font in fonts {
      _ = TextLine("Ag", font)
      _ = ellipsis(font)
    }
  }

  static func ellipsisWidth(_ font: NSFont) -> CGFloat {
    TextLine("…", font).width
  }

  static func width(of line: CTLine) -> CGFloat {
    CTLineGetTypographicBounds(line, nil, nil, nil)
  }

  @MainActor func fitted(_ width: CGFloat) -> CTLine? {
    guard width > 0 else { return nil }
    guard self.width > width else { return line }
    return CTLineCreateTruncatedLine(line, Double(width), truncation, Self.ellipsis(font))
  }

  @MainActor func draw(
    at x: CGFloat, top: CGFloat, width: CGFloat, _ color: CGColor, _ context: CGContext
  ) {
    if let fitted = fitted(width) {
      draw(fitted, at: x, top: top, color, context)
    }
  }

  func draw(at x: CGFloat, top: CGFloat, _ color: CGColor, _ context: CGContext) {
    draw(line, at: x, top: top, color, context)
  }

  func draw(_ line: CTLine, at x: CGFloat, top: CGFloat, _ color: CGColor, _ context: CGContext) {
    context.saveGState()
    context.setFillColor(color)
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    context.textPosition = CGPoint(x: x, y: top + ascent)
    CTLineDraw(line, context)
    context.restoreGState()
  }
}
