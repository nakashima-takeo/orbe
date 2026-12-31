import AppKit

struct HomeExitOrigin: Equatable {
  let card: CGRect
  let inputScroll: HomeInputScroll?
}

struct HomeInputScroll: Equatable {
  let visibleHeight: CGFloat
  let firstCharacter: Int
  let offsetInLine: CGFloat
  private let skillPrefix: SkillPrefix?

  @MainActor
  init?(_ textView: NSTextView?) {
    guard let textView, let clip = textView.enclosingScrollView?.contentView,
      let layout = textView.layoutManager, let container = textView.textContainer,
      container.size.width > 0
    else { return nil }
    let visible = textView.convert(clip.bounds, from: clip)
    let hidden = textView.bounds.height - visible.height
    guard visible.height > 0, hidden >= 1 else { return nil }
    let top = min(hidden, max(0, visible.minY)) - textView.textContainerOrigin.y
    let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: max(0, top)), in: container)
    guard layout.isValidGlyphIndex(glyph) else { return nil }
    var range = NSRange()
    let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
    visibleHeight = visible.height
    firstCharacter = layout.characterIndexForGlyph(at: range.location)
    offsetInLine = top - line.minY
    skillPrefix = SkillPrefix(textView.string)
  }

  func characterIndex(for skill: String?) -> Int {
    guard let skill else { return firstCharacter }
    let prefixLength = skill.utf16.count + 1
    guard let skillPrefix, skillPrefix.tag == skill else { return prefixLength + firstCharacter }
    if firstCharacter < skillPrefix.bodyStart {
      return min(skill.utf16.count, max(0, firstCharacter - skillPrefix.tagStart))
    }
    return prefixLength + firstCharacter - skillPrefix.bodyStart
  }

  private struct SkillPrefix: Equatable {
    let tag: String
    let tagStart: Int
    let bodyStart: Int

    init?(_ input: String) {
      let command = input.drop(while: \.isWhitespace)
      guard command.first == "/" else { return nil }
      let token = command.prefix { !$0.isWhitespace }
      let body = input[token.endIndex...].drop(while: \.isWhitespace)
      tag = String(token)
      tagStart = token.startIndex.utf16Offset(in: input)
      bodyStart = body.startIndex.utf16Offset(in: input)
    }
  }
}

struct HomeExitTextState: Equatable {
  private let visibleHeight: CGFloat
  private let firstCharacter: Int
  private let offsetInLine: CGFloat
  private let rowHeight: CGFloat
  private let turnRowHeight: CGFloat
  private let remaining: CGFloat

  init?(motion: HomeExitMotion, textMetrics: HarnessTextMetrics, skill: String?) {
    guard let scroll = motion.inputScroll, motion.textRemaining > 0 else { return nil }
    visibleHeight = scroll.visibleHeight
    firstCharacter = scroll.characterIndex(for: skill)
    offsetInLine = scroll.offsetInLine
    rowHeight = textMetrics.rowHeight(Theme.Layout.harnessComposerInputLineHeight)
    turnRowHeight = textMetrics.userTurnTypography.lineHeight
    remaining = motion.textRemaining
  }

  @MainActor
  func draw(
    layoutManager: NSLayoutManager, in container: NSTextContainer, origin: NSPoint,
    dirtyRect: NSRect, anchorOffset: CGFloat
  ) {
    guard !dirtyRect.isEmpty else { return }
    layoutManager.ensureLayout(for: container)
    let glyphCount = layoutManager.numberOfGlyphs
    guard glyphCount > 0, let length = layoutManager.textStorage?.length, length > 0 else { return }
    let lastLine = layoutManager.lineFragmentRect(forGlyphAt: glyphCount - 1, effectiveRange: nil)
    let contentHeight = max(lastLine.maxY, layoutManager.extraLineFragmentRect.maxY)
    let lineCount = max(1, Int((contentHeight / turnRowHeight).rounded()))
    let top = (turnRowHeight - rowHeight) / 2
    let settledHeight = contentHeight - turnRowHeight + rowHeight
    let windowHeight = settledHeight + (visibleHeight - settledHeight) * remaining
    let clipRect = NSRect(
      x: dirtyRect.minX, y: origin.y + top + anchorOffset * remaining,
      width: dirtyRect.width, height: max(0, windowHeight))
    let activeRect = clipRect.intersection(dirtyRect)
    guard !activeRect.isEmpty else { return }

    let firstGlyph = layoutManager.glyphIndexForCharacter(at: min(firstCharacter, length - 1))
    let firstLine = layoutManager.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil)
    let inputTop = firstLine.minY / turnRowHeight * rowHeight + offsetInLine
    let offset = (anchorOffset - inputTop) * remaining
    let delta = (rowHeight - turnRowHeight) * remaining
    let step = turnRowHeight + delta
    let startY = origin.y + offset
    let rounding = CGFloat(0.25)
    let lower = (activeRect.minY - startY - turnRowHeight - rounding) / step
    let upper = (activeRect.maxY - startY + rounding) / step
    let minRow = max(0, Int(floor(lower)) + 1)
    let maxRow = min(lineCount - 1, Int(ceil(upper)) - 1)
    guard minRow <= maxRow else { return }

    let midY = (CGFloat(minRow) + 0.5) * turnRowHeight
    guard midY < lastLine.maxY else { return }
    var glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: midY), in: container)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSBezierPath(rect: activeRect).addClip()
    for row in minRow...maxRow {
      guard glyph < glyphCount else { break }
      var range = NSRange()
      let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
      let shift = ((offset + CGFloat(row) * delta) * 2).rounded() / 2
      let point = NSPoint(x: origin.x, y: origin.y + shift)
      if line.offsetBy(dx: point.x, dy: point.y).intersects(activeRect) {
        layoutManager.drawGlyphs(forGlyphRange: range, at: point)
      }
      glyph = NSMaxRange(range)
    }
  }
}
