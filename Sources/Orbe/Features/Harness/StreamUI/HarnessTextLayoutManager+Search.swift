import AppKit

/// 検索の一致の矩形と地の描画。
extension HarnessTextLayoutManager {
  /// 文字範囲の、行ごとの矩形。
  func searchMatchRects(
    for characterRange: NSRange, in container: NSTextContainer, origin: NSPoint
  ) -> [NSRect] {
    let glyphs = glyphRange(forCharacterRange: characterRange, actualCharacterRange: nil)
    var rects: [NSRect] = []
    enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, lineRange, _ in
      let part = NSIntersectionRange(lineRange, glyphs)
      guard part.length > 0 else { return }
      let runRect = self.boundingRect(forGlyphRange: part, in: container)
      let minX = origin.x + runRect.minX
      let maxX = self.exactTrailingX(of: part, runRect: runRect, in: container, origin: origin)
      let baselineY = origin.y + lineRect.minY + self.location(forGlyphAt: part.location).y
      rects.append(
        NSRect(
          x: minX, y: baselineY - self.baseFont.ascender, width: max(0, maxX - minX),
          height: self.baseFont.ascender - self.baseFont.descender))
    }
    return rects
  }

  /// 現在の一致の文字を、地の上で読める色にする（リンクやコードの色は一致の地に沈む）。
  func updateCurrentSearchTextColor() {
    guard let length = textStorage?.length, length > 0 else { return }
    removeTemporaryAttribute(
      .foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
    guard let currentSearchIndex, searchRanges.indices.contains(currentSearchIndex) else { return }
    addTemporaryAttribute(
      .foregroundColor, value: Theme.Color.textPrimary,
      forCharacterRange: searchRanges[currentSearchIndex])
  }

  func drawSearchMatches(
    forGlyphRange glyphsToShow: NSRange, in container: NSTextContainer, at origin: NSPoint
  ) {
    guard !searchRanges.isEmpty else { return }
    let shown = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    for (index, range) in searchRanges.enumerated() where index != currentSearchIndex {
      guard range.location < NSMaxRange(shown) else { break }
      guard NSIntersectionRange(range, shown).length > 0 else { continue }
      Theme.Color.editorFindMatch.setFill()
      searchMatchRects(for: range, in: container, origin: origin).forEach {
        $0.fill(using: .sourceOver)
      }
    }
    if let currentSearchIndex, searchRanges.indices.contains(currentSearchIndex) {
      Theme.Color.editorFindMatchCurrent.setFill()
      searchMatchRects(for: searchRanges[currentSearchIndex], in: container, origin: origin)
        .forEach { $0.fill(using: .sourceOver) }
    }
  }
}

extension HarnessSelectableTextView: HarnessSearchTextLocating {
  var searchString: String { string }

  func isSearchMatchTruncated(_ range: NSRange) -> Bool { false }

  func searchMatchRect(for range: NSRange) -> NSRect? {
    guard let container = textContainer, NSMaxRange(range) <= (textStorage?.length ?? 0) else {
      return nil
    }
    harnessLayoutManager.ensureLayout(for: container)
    return harnessLayoutManager.searchMatchRects(
      for: range, in: container, origin: textContainerOrigin
    ).reduce(nil) { $0?.union($1) ?? $1 }
  }
}
