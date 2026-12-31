import AppKit
import CoreText

extension HarnessTextLayoutManager {
  func linkHitRects(in container: NSTextContainer, origin: NSPoint) -> [LinkHitRect] {
    ensureLayout(for: container)
    let count = numberOfGlyphs
    guard count > 0 else { return [] }
    var hits: [LinkHitRect] = []
    let fullRange = NSRange(location: 0, length: count)
    enumerateLineFragments(forGlyphRange: fullRange) { lineRect, _, _, lineRange, _ in
      let segments = self.linkSegments(
        inLineRange: lineRange, lineRect: lineRect, container: container, origin: origin)
      for segment in segments {
        hits.append(LinkHitRect(payload: segment.payload, rect: segment.hitRect))
      }
    }
    return hits
  }

  func codeChipRects(in container: NSTextContainer, origin: NSPoint) -> [NSRect] {
    ensureLayout(for: container)
    let count = numberOfGlyphs
    guard count > 0 else { return [] }
    var rects: [NSRect] = []
    let fullRange = NSRange(location: 0, length: count)
    enumerateLineFragments(forGlyphRange: fullRange) { lineRect, _, _, lineRange, _ in
      rects.append(
        contentsOf: self.codeChipRectsInLine(
          lineRange: lineRange, lineRect: lineRect, container: container, origin: origin))
    }
    return rects
  }

  func linkHit(
    at localPoint: NSPoint, in container: NSTextContainer, origin: NSPoint
  ) -> HarnessInlineLinkPayload? {
    linkHitRects(in: container, origin: origin)
      .first { $0.rect.contains(localPoint) }?.payload
  }

  func containsNonControlGlyph(in characterRange: NSRange) -> Bool {
    let glyphs = glyphRange(forCharacterRange: characterRange, actualCharacterRange: nil)
    return (glyphs.location..<NSMaxRange(glyphs)).contains { index in
      !isControlGlyph(at: index)
        && NSLocationInRange(characterIndexForGlyph(at: index), characterRange)
    }
  }

  func characterIndex(
    onGlyphAt localPoint: NSPoint, in container: NSTextContainer, origin: NSPoint
  ) -> Int? {
    ensureLayout(for: container)
    guard numberOfGlyphs > 0, let storage = textStorage else { return nil }
    let point = NSPoint(x: localPoint.x - origin.x, y: localPoint.y - origin.y)
    let glyph = glyphIndex(for: point, in: container)
    let character = characterIndexForGlyph(at: glyph)
    let glyphRect = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
    guard glyphRect.contains(point), character < storage.length else { return nil }
    let unit = (storage.string as NSString).character(at: character)
    guard let scalar = UnicodeScalar(unit), CharacterSet.newlines.contains(scalar) else {
      return character
    }
    return nil
  }

  func boundingRectForLink(
    id: Int, in container: NSTextContainer, origin: NSPoint
  ) -> NSRect? {
    var unionRect: NSRect?
    for hit in linkHitRects(in: container, origin: origin) where hit.payload.id == id {
      unionRect = unionRect.map { $0.union(hit.rect) } ?? hit.rect
    }
    return unionRect
  }

  func boundingRectForLink(
    id: Int, inCharacterRange characterRange: NSRange, in container: NSTextContainer,
    origin: NSPoint
  ) -> NSRect? {
    ensureLayout(for: container)
    guard let storage = textStorage, characterRange.location >= 0, characterRange.length > 0,
      characterRange.location <= storage.length - characterRange.length, numberOfGlyphs > 0
    else { return nil }
    let glyphs = glyphRange(forCharacterRange: characterRange, actualCharacterRange: nil)
    guard glyphs.length > 0 else { return nil }
    var rect = NSRect.null
    enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, lineRange, _ in
      let segments = self.linkSegments(
        inLineRange: lineRange, lineRect: lineRect, container: container, origin: origin)
      for segment in segments where segment.payload.id == id {
        rect = rect.union(segment.hitRect)
      }
    }
    return rect.isNull ? nil : rect
  }

  func caretRect(in container: NSTextContainer, origin: NSPoint) -> NSRect? {
    guard showsCaret else { return nil }
    ensureLayout(for: container)
    let caretHeight = textMetrics.length(Theme.Layout.harnessStreamCaretHeight)
    let caretWidth = textMetrics.length(Theme.Layout.harnessStreamCaretWidth)
    let extraRect = extraLineFragmentRect
    if extraRect.height > 0 {
      let baselineY = origin.y + extraRect.minY + lineLayoutDelegate.baseline
      let centerY = baselineY - (baseFont.ascender + baseFont.descender) / 2
      return NSRect(
        x: origin.x + extraRect.minX,
        y: centerY - caretHeight / 2,
        width: caretWidth,
        height: caretHeight
      )
    }
    let count = numberOfGlyphs
    guard count > 0 else {
      let baselineY = origin.y + lineLayoutDelegate.baseline
      let centerY = baselineY - (baseFont.ascender + baseFont.descender) / 2
      return NSRect(
        x: origin.x,
        y: centerY - caretHeight / 2,
        width: caretWidth,
        height: caretHeight
      )
    }
    let lastGlyph = count - 1
    var lineRange = NSRange(location: 0, length: 0)
    let lineRect = lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: &lineRange)
    let usedRect = lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
    let visibleEnd = lastVisibleGlyph(in: lineRange) ?? lastGlyph
    let visibleRange = NSRange(
      location: lineRange.location, length: visibleEnd - lineRange.location + 1)
    let lastChar = characterIndexForGlyph(at: visibleEnd)
    let isCodeTail =
      (textStorage?.attribute(.harnessInlineCodeChipId, at: lastChar, effectiveRange: nil) as? Int)
      != nil
    let chipTail: CGFloat = isCodeTail ? chipPadX : 0
    let runRect = boundingRect(forGlyphRange: visibleRange, in: container)
    let rawTrailingX =
      runRect.width > 0
      ? exactTrailingX(of: visibleRange, runRect: runRect, in: container, origin: origin)
      : origin.x + usedRect.maxX
    let trailingX = max(origin.x + usedRect.minX, rawTrailingX) + chipTail
    let baselineY = origin.y + lineRect.minY + location(forGlyphAt: visibleEnd).y
    let centerY = baselineY - (baseFont.ascender + baseFont.descender) / 2
    return NSRect(
      x: trailingX + textMetrics.length(Theme.Layout.harnessStreamCaretLeadingGap),
      y: centerY - caretHeight / 2,
      width: caretWidth,
      height: caretHeight
    )
  }

  func drawCodeChips(
    forGlyphRange glyphsToShow: NSRange, in container: NSTextContainer, at origin: NSPoint
  ) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let inset = Theme.Stroke.hairline / 2
    let radius = chipRadius
    let innerRadius = max(0, radius - inset)
    enumerateLineFragments(forGlyphRange: glyphsToShow) { lineRect, _, _, lineRange, _ in
      let chips = self.codeChipRectsInLine(
        lineRange: lineRange, lineRect: lineRect, container: container, origin: origin)
      for chipRect in chips {
        Theme.Color.harnessMdInlineCodeBg.setFill()
        NSBezierPath(roundedRect: chipRect, xRadius: radius, yRadius: radius).fill()
        let borderRect = chipRect.insetBy(dx: inset, dy: inset)
        let borderPath = NSBezierPath(
          roundedRect: borderRect, xRadius: innerRadius, yRadius: innerRadius)
        borderPath.lineWidth = Theme.Stroke.hairline
        Theme.Color.harnessMdInlineCodeBorder.setStroke()
        borderPath.stroke()
      }
    }
  }

  func drawLinkUnderlines(
    forGlyphRange glyphsToShow: NSRange, in container: NSTextContainer, at origin: NSPoint
  ) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    enumerateLineFragments(forGlyphRange: glyphsToShow) { lineRect, _, _, lineRange, _ in
      let segments = self.linkSegments(
        inLineRange: lineRange, lineRect: lineRect, container: container, origin: origin)
      for segment in segments {
        let color =
          segment.payload.id == self.hoveredLinkId
          ? Theme.Color.accentBright
          : Theme.Color.harnessMdLinkUnderline
        color.setFill()
        segment.underlineRect.fill()
      }
    }
  }

  func exactTrailingX(
    of glyphRange: NSRange, runRect: NSRect, in container: NSTextContainer, origin: NSPoint
  ) -> CGFloat {
    let fallback = origin.x + runRect.maxX
    guard glyphRange.length > 0, let storage = textStorage else { return fallback }
    let lastGlyph = NSMaxRange(glyphRange) - 1
    let charIndex = characterIndexForGlyph(at: lastGlyph)
    guard charIndex < storage.length,
      let kern = storage.attribute(.harnessBoundaryKern, at: charIndex, effectiveRange: nil)
        as? CGFloat,
      kern > 0
    else { return fallback }
    let nsString = storage.string as NSString
    let composedRange = nsString.rangeOfComposedCharacterSequence(at: charIndex)
    let charGlyphs = self.glyphRange(forCharacterRange: composedRange, actualCharacterRange: nil)
    let tailGlyphs = NSIntersectionRange(charGlyphs, glyphRange)
    guard tailGlyphs.length > 0 else { return fallback }
    let tailRect = boundingRect(forGlyphRange: tailGlyphs, in: container)
    var attrs = storage.attributes(at: charIndex, effectiveRange: nil)
    attrs.removeValue(forKey: .kern)
    attrs.removeValue(forKey: .harnessBoundaryKern)
    let naturalText = NSAttributedString(
      string: nsString.substring(with: composedRange), attributes: attrs)
    let ctLine = CTLineCreateWithAttributedString(naturalText)
    let naturalWidth = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
    return min(fallback, origin.x + tailRect.minX + naturalWidth)
  }

  private func codeChipRectsInLine(
    lineRange: NSRange, lineRect: NSRect, container: NSTextContainer, origin: NSPoint
  ) -> [NSRect] {
    guard let storage = textStorage else { return [] }
    var rects: [NSRect] = []
    let lineEnd = NSMaxRange(lineRange)
    var index = lineRange.location
    while index < lineEnd {
      if isControlGlyph(at: index) {
        index += 1
        continue
      }
      let charIndex = characterIndexForGlyph(at: index)
      guard charIndex < storage.length,
        let chipId = storage.attribute(.harnessInlineCodeChipId, at: charIndex, effectiveRange: nil)
          as? Int
      else {
        index += 1
        continue
      }
      var end = index + 1
      while end < lineEnd, !isControlGlyph(at: end) {
        let nextChar = characterIndexForGlyph(at: end)
        guard nextChar < storage.length,
          let nextChip = storage.attribute(
            .harnessInlineCodeChipId, at: nextChar, effectiveRange: nil) as? Int,
          nextChip == chipId
        else { break }
        end += 1
      }
      let runGlyphRange = NSRange(location: index, length: end - index)
      let runRect = boundingRect(forGlyphRange: runGlyphRange, in: container)
      let minX = origin.x + runRect.minX
      let maxX = max(
        minX, exactTrailingX(of: runGlyphRange, runRect: runRect, in: container, origin: origin))
      let baselineY = origin.y + lineRect.minY + location(forGlyphAt: index).y
      rects.append(
        NSRect(
          x: minX - chipPadX,
          y: baselineY - codeFont.ascender - chipPadY,
          width: (maxX - minX) + chipPadX * 2,
          height: (codeFont.ascender - codeFont.descender) + chipPadY * 2
        ))
      index = end
    }
    return rects
  }

  private func linkSegments(
    inLineRange lineRange: NSRange, lineRect: NSRect, container: NSTextContainer, origin: NSPoint
  ) -> [UnderlineSegment] {
    guard let storage = textStorage else { return [] }
    var segments: [UnderlineSegment] = []
    let lineEnd = NSMaxRange(lineRange)
    var index = lineRange.location
    while index < lineEnd {
      if isControlGlyph(at: index) {
        index += 1
        continue
      }
      let charIndex = characterIndexForGlyph(at: index)
      guard charIndex < storage.length,
        let payload = storage.attribute(.harnessLinkInstance, at: charIndex, effectiveRange: nil)
          as? HarnessInlineLinkPayload
      else {
        index += 1
        continue
      }
      let chipId =
        storage.attribute(.harnessInlineCodeChipId, at: charIndex, effectiveRange: nil) as? Int
      var end = index + 1
      while end < lineEnd, !isControlGlyph(at: end) {
        let nextChar = characterIndexForGlyph(at: end)
        guard nextChar < storage.length,
          let nextPayload = storage.attribute(
            .harnessLinkInstance, at: nextChar, effectiveRange: nil) as? HarnessInlineLinkPayload,
          nextPayload.id == payload.id,
          (storage.attribute(.harnessInlineCodeChipId, at: nextChar, effectiveRange: nil) as? Int)
            == chipId
        else { break }
        end += 1
      }
      let runGlyphRange = NSRange(location: index, length: end - index)
      if let segment = makeUnderlineSegment(
        payload: payload, chipId: chipId, runGlyphRange: runGlyphRange,
        lineRect: lineRect, container: container, origin: origin)
      {
        segments.append(segment)
      }
      index = end
    }
    return segments
  }

  // swiftlint:disable:next function_parameter_count
  private func makeUnderlineSegment(
    payload: HarnessInlineLinkPayload,
    chipId: Int?,
    runGlyphRange: NSRange,
    lineRect: NSRect,
    container: NSTextContainer,
    origin: NSPoint
  ) -> UnderlineSegment? {
    let runRect = boundingRect(forGlyphRange: runGlyphRange, in: container)
    let minX = origin.x + runRect.minX
    let maxX = max(
      minX, exactTrailingX(of: runGlyphRange, runRect: runRect, in: container, origin: origin))
    guard maxX > minX else { return nil }
    let baselineY = origin.y + lineRect.minY + location(forGlyphAt: runGlyphRange.location).y
    let hairline = Theme.Stroke.hairline
    if chipId != nil {
      let underlineY =
        baselineY - codeFont.descender + chipPadY + textMetrics.length(Theme.Space.hair)
      let underlineRect = NSRect(x: minX, y: underlineY, width: maxX - minX, height: hairline)
      let hitTop = baselineY - codeFont.ascender - chipPadY
      let hitBottom = underlineY + hairline
      let hitRect = NSRect(
        x: minX - chipPadX,
        y: hitTop,
        width: (maxX - minX) + chipPadX * 2,
        height: max(0, hitBottom - hitTop)
      )
      return UnderlineSegment(
        payload: payload, underlineRect: underlineRect, hitRect: hitRect)
    }
    let underlineY = baselineY + textMetrics.length(Theme.Layout.harnessMdLinkUnderlineOffset)
    let underlineRect = NSRect(x: minX, y: underlineY, width: maxX - minX, height: hairline)
    let hitTop = baselineY - baseFont.ascender
    let hitBottom = max(baselineY - baseFont.descender, underlineY + hairline)
    let hitRect = NSRect(
      x: minX,
      y: hitTop,
      width: maxX - minX,
      height: max(0, hitBottom - hitTop)
    )
    return UnderlineSegment(
      payload: payload, underlineRect: underlineRect, hitRect: hitRect)
  }

  private func isControlGlyph(at glyphIndex: Int) -> Bool {
    propertyForGlyph(at: glyphIndex).contains(.controlCharacter)
  }

  private func lastVisibleGlyph(in lineRange: NSRange) -> Int? {
    var index = NSMaxRange(lineRange) - 1
    while index >= lineRange.location {
      if !isControlGlyph(at: index) { return index }
      index -= 1
    }
    return nil
  }
}
