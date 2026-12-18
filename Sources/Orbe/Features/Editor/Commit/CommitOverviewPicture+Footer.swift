import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

extension CommitOverviewPicture {
  static func footer(
    _ footer: CommitOverviewValue.Footer, hovered: CommitOverviewControl?, width: CGFloat,
    language: Language
  ) -> Section {
    var composer = FooterComposer(
      footer: footer, hovered: hovered, width: width, l10n: LocalizationStore(language: language))
    return composer.build()
  }
}

@MainActor
private struct FooterComposer {
  let footer: CommitOverviewValue.Footer
  let hovered: CommitOverviewControl?
  let width: CGFloat
  let l10n: LocalizationStore
  var elements: [ZoneElement] = []
  var y: CGFloat = 0

  mutating func build() -> CommitOverviewPicture.Section {
    if let parentSha = footer.firstParentShortSha {
      y += Size.editorCommitOverviewMergeNoteTop
      placeMergeNote(parentSha: parentSha)
    }
    if footer.state != .ready {
      y += Size.editorCommitOverviewStateTop
      placeStateCard()
    }
    return CommitOverviewPicture.Section(layer: ZoneLayer(elements: elements), height: y)
  }

  private mutating func placeMergeNote(parentSha: String) {
    let padX = Size.editorCommitOverviewMergeNotePadX
    let padY = Size.editorCommitOverviewMergeNotePadY
    let sansFont = Fonts.editorCommitOverviewMergeNote
    let monoFont = Fonts.editorCommitOverviewMergeSha
    let lineHeight = ceil(sansFont.ascender - sansFont.descender + sansFont.leading)
    let segments = mergeNoteSegments(parentSha: parentSha, sansFont: sansFont, monoFont: monoFont)
    let styled = ZoneStyledText(
      segments.map { ($0.0, ZoneTextStyle(font: $0.1, color: Ink.textSecondary)) })
    let typeset = ZoneTextLayout.typeset(styled, width: max(1, width - padX * 2))
    let boxWidth = min(width, ceil(typeset.lines.map(\.width).max() ?? 0) + padX * 2)
    let boxHeight = padY * 2 + CGFloat(max(1, typeset.lines.count)) * lineHeight

    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: 0, y: y, width: boxWidth, height: boxHeight),
          radius: .init(Size.editorCommitOverviewMergeNoteRadius),
          fill: Ink.surfaceInk.withAlphaComponent(
            Theme.Opacity.editorCommitOverviewMergeNoteGround),
          stroke: .init(color: Ink.editorCommitOverviewCardBorder, width: Theme.Stroke.hairline))))

    let source = styled.string as NSString
    let styleRanges = utf16Ranges(segments)
    for (row, line) in typeset.lines.enumerated() {
      let baseline = PrCommentStyle.baseline(
        top: y + padY + CGFloat(row) * lineHeight, height: lineHeight, font: sansFont)
      elements.append(
        .text(
          ZoneTextLine(
            origin: CGPoint(x: padX, y: baseline),
            runs: textRuns(in: line.range, source: source, styleRanges: styleRanges))))
    }
    y += boxHeight
  }

  private func mergeNoteSegments(parentSha: String, sansFont: NSFont, monoFont: NSFont)
    -> [(String, NSFont)]
  {
    let template = l10n.string(.editorCommitMergeNote)
    guard let range = template.range(of: "%@") else { return [(template, sansFont)] }
    var segments: [(String, NSFont)] = []
    let prefix = String(template[..<range.lowerBound])
    let suffix = String(template[range.upperBound...])
    if !prefix.isEmpty { segments.append((prefix, sansFont)) }
    segments.append((parentSha, monoFont))
    if !suffix.isEmpty { segments.append((suffix, sansFont)) }
    return segments
  }

  private func utf16Ranges(_ segments: [(String, NSFont)]) -> [(Range<Int>, NSFont)] {
    var offset = 0
    return segments.map { text, font in
      let length = text.utf16.count
      defer { offset += length }
      return (offset..<(offset + length), font)
    }
  }

  private func textRuns(
    in lineRange: NSRange, source: NSString, styleRanges: [(Range<Int>, NSFont)]
  ) -> [ZoneTextRun] {
    let lineStart = lineRange.location
    let lineEnd = NSMaxRange(lineRange)
    var runs: [ZoneTextRun] = []
    for (range, font) in styleRanges {
      let start = max(lineStart, range.lowerBound)
      let end = min(lineEnd, range.upperBound)
      guard start < end else { continue }
      let text = source.substring(with: NSRange(location: start, length: end - start))
      runs.append(ZoneTextRun(text, font: font, color: Ink.textSecondary))
    }
    return runs
  }

  private mutating func placeStateCard() {
    let cardWidth = min(width, Size.editorCommitOverviewStateMaxWidth)
    let padX = Size.editorCommitOverviewStatePadX
    let padY = Size.editorCommitOverviewStatePadY
    let innerWidth = max(1, cardWidth - padX * 2)
    var cardElements: [ZoneElement] = []
    var cardY = y + padY

    func addLines(_ text: String, font: NSFont, factor: CGFloat, color: NSColor) {
      let lineHeight = (font.pointSize * factor).rounded()
      let lines = PrCommentStyle.wrapped(text, font, width: innerWidth)
      for (row, line) in lines.enumerated() {
        let baseline = PrCommentStyle.baseline(
          top: cardY + CGFloat(row) * lineHeight, height: lineHeight, font: font)
        cardElements.append(
          .text(
            ZoneTextLine(
              origin: CGPoint(x: padX, y: baseline),
              runs: [ZoneTextRun(line, font: font, color: color)])))
      }
      cardY += CGFloat(max(1, lines.count)) * lineHeight
    }

    switch footer.state {
    case .loading:
      addLines(
        l10n.string(.commonLoading), font: Fonts.editorCommitOverviewStateBody,
        factor: Fonts.editorCommitOverviewStateBodyLineHeight, color: Ink.editorMuted)
    case .empty:
      addLines(
        l10n.string(.editorCommitEmptyTitle), font: Fonts.editorCommitOverviewStateTitle,
        factor: 1.35, color: Ink.textPrimary)
      cardY += Size.editorCommitOverviewStateGap
      addLines(
        l10n.string(.editorCommitEmptyBody), font: Fonts.editorCommitOverviewStateBody,
        factor: Fonts.editorCommitOverviewStateBodyLineHeight, color: Ink.editorMuted)
    case .failed(let failure):
      addLines(
        l10n.string(.editorCommitUnavailableTitle), font: Fonts.editorCommitOverviewStateTitle,
        factor: 1.35, color: Ink.textPrimary)
      cardY += Size.editorCommitOverviewStateGap
      addLines(
        CommitOverviewPicture.failureMessage(failure, l10n: l10n),
        font: Fonts.editorCommitOverviewStateBody,
        factor: Fonts.editorCommitOverviewStateBodyLineHeight, color: Ink.editorMuted)
      cardY += Size.editorCommitOverviewStateButtonTop
      cardY = placeReloadButton(x: padX, top: cardY, into: &cardElements)
    case .ready:
      break
    }

    let cardHeight = (cardY - y) + padY
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: 0, y: y, width: cardWidth, height: cardHeight),
          radius: .init(Size.editorCommitOverviewStateRadius),
          fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorCommitOverviewStateGround),
          stroke: .init(color: Ink.editorCommitOverviewCardBorder, width: Theme.Stroke.hairline))))
    elements += cardElements
    y += cardHeight
  }

  private func placeReloadButton(
    x: CGFloat, top: CGFloat, into target: inout [ZoneElement]
  ) -> CGFloat {
    let title = l10n.string(.editorScmRefresh)
    let font = Fonts.editorTextButton
    let height = Size.editorTextButton
    let padX = Size.editorTextButtonPadX
    let glyph = Size.editorCommitOverviewStateGlyph
    let gap = Size.editorTextButtonGap
    let width = padX * 2 + glyph + gap + ceil(PrCommentStyle.width(title, font))
    let rect = CGRect(x: x, y: top, width: width, height: height)
    let alpha =
      hovered == .reload
      ? Theme.Opacity.editorTextButtonFillHover : Theme.Opacity.editorTextButtonFill
    target.append(
      .box(
        ZoneBox(
          frame: rect, radius: .init(Size.editorTextButtonRadius),
          fill: Ink.surfaceInk.withAlphaComponent(alpha))))
    target.append(
      .image(
        ZoneImage(
          frame: CGRect(x: x + padX, y: rect.midY - glyph / 2, width: glyph, height: glyph),
          image: CommitOverviewGlyphs.refresh)))
    target.append(
      .text(
        ZoneTextLine(
          origin: CGPoint(
            x: x + padX + glyph + gap,
            y: PrCommentStyle.baseline(top: top, height: height, font: font)),
          runs: [ZoneTextRun(title, font: font, color: Ink.textPrimary)])))
    target.append(.button(ZoneButton(id: CommitOverviewControl.reload, frame: rect)))
    return top + height
  }
}

/// コミット概要に置く印の画像（参照の同一性で面が使い回せるよう静的キャッシュする）。
@MainActor
private enum CommitOverviewGlyphs {
  static let refresh = EditorGlyphs.image(
    EditorGlyphs.refresh, size: Size.editorCommitOverviewStateGlyph, color: Ink.textPrimary)
}
