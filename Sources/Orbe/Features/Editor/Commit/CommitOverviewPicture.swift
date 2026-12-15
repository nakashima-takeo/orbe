import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// コミット概要の押せる部品。
enum CommitOverviewControl: Hashable {
  case reload
}

/// コミット概要の描画値（`CommitOverviewZone` が `CommitSummary`・`CommitDetailStore`・`isUnpushed` から導く）。
struct CommitOverviewValue: Equatable {
  struct Stats: Equatable {
    let fileCount: Int
    let added: Int
    let deleted: Int
  }

  enum State: Equatable {
    case loading
    case ready
    case empty
    case failed(GitCommitDetailFailure)
  }

  let oid: String
  let shortSha: String
  let subject: String
  let body: String
  let author: String?
  let authoredAt: Date?
  let isUnpushed: Bool
  let firstParentShortSha: String?
  let stats: Stats?
  let state: State
  let now: Date
  let language: Language
}

/// コミット概要・マージ注記・空/エラー/読み込み中カードの絵を組む純関数。
@MainActor
enum CommitOverviewPicture {
  static func contentWidth(_ width: CGFloat) -> CGFloat {
    max(
      1,
      min(width, Size.editorCommitOverviewMaxWidth) - Size.editorCommitOverviewLeading
        - Size.editorCommitOverviewTrailing)
  }

  static func render(
    _ value: CommitOverviewValue, hovered: CommitOverviewControl?, width: CGFloat
  ) -> ZonePicture {
    var composer = Composer(
      value: value, hovered: hovered, width: contentWidth(width),
      l10n: LocalizationStore(language: value.language))
    return composer.build()
  }

  static func failureMessage(_ failure: GitCommitDetailFailure, l10n: LocalizationStore) -> String {
    switch failure {
    case .commitMissing: l10n.string(.editorCommitFailureMissing)
    case .shallowParentMissing: l10n.string(.editorCommitFailureShallowParent)
    case .parentMissing: l10n.string(.editorCommitFailureParentMissing)
    case .failed: l10n.string(.editorCommitFailureRead)
    }
  }
}

@MainActor
private struct Composer {
  let value: CommitOverviewValue
  let hovered: CommitOverviewControl?
  let width: CGFloat
  let l10n: LocalizationStore
  var elements: [ZoneElement] = []
  var texts: [ZoneText] = []
  var y: CGFloat = 0

  mutating func build() -> ZonePicture {
    placeMeta()
    y = Size.editorCommitOverviewMetaHeight + Size.editorCommitOverviewTitleTop
    placeTitle()
    if !value.body.isEmpty {
      y += Size.editorCommitOverviewBodyTop
      placeBody()
    }
    if let parentSha = value.firstParentShortSha {
      y += Size.editorCommitOverviewMergeNoteTop
      placeMergeNote(parentSha: parentSha)
    }
    if value.state != .ready {
      y += Size.editorCommitOverviewStateTop
      placeStateCard()
    }
    let origin = CGPoint(x: Size.editorCommitOverviewLeading, y: Size.editorCommitOverviewTop)
    let height = Size.editorCommitOverviewTop + y + Size.editorCommitOverviewBottom
    return ZonePicture(
      height: height, layers: [(origin, ZoneLayer(elements: elements, texts: texts))])
  }

  private mutating func placeMeta() {
    let font = Fonts.editorCommitOverviewMeta
    let gap = Size.editorCommitOverviewMetaGap
    var strip = Strip(top: 0, height: Size.editorCommitOverviewMetaHeight, right: width)
    strip.text(l10n.string(.editorCommitLabel), font, Ink.editorMuted)
    strip.gap(gap)
    placeShaPill(into: &strip, font: font)

    if let author = value.author {
      appendSeparator(&strip, font: font, gap: gap)
      strip.avatar(
        author, side: Size.editorCommitOverviewAvatar, font: Fonts.editorCommitOverviewAvatar)
      strip.gap(Size.editorCommitOverviewAvatarGap)
      strip.text(author, font, Ink.textSecondary)
    }
    if let authoredAt = value.authoredAt {
      appendSeparator(&strip, font: font, gap: gap)
      strip.text(
        ElapsedText.ago(authoredAt, now: value.now, language: value.language), font, Ink.editorMuted
      )
    }
    if value.isUnpushed {
      appendSeparator(&strip, font: font, gap: gap)
      strip.text(l10n.string(.editorCommitUnpushed), font, Ink.accentBright)
    }
    if let stats = value.stats {
      appendSeparator(&strip, font: font, gap: gap)
      let files = l10n.plural(
        stats.fileCount, one: .editorCommitChangedFilesOne, other: .editorCommitChangedFilesOther)
      strip.text(files, font, Ink.editorMuted)
      if stats.added > 0 || stats.deleted > 0 {
        appendSeparator(&strip, font: font, gap: gap)
        let linesFont = Fonts.editorCommitOverviewLines
        if stats.added > 0 { strip.text("+\(stats.added.formatted())", linesFont, Ink.diffAdded) }
        if stats.added > 0 && stats.deleted > 0 { strip.gap(Size.editorCommitOverviewLinesGap) }
        if stats.deleted > 0 {
          strip.text("−\(stats.deleted.formatted())", linesFont, Ink.diffRemoved)
        }
      }
    }
    elements += strip.elements
  }

  private func appendSeparator(_ strip: inout Strip, font: NSFont, gap: CGFloat) {
    strip.gap(gap)
    strip.text("·", font, Ink.editorMuted)
    strip.gap(gap)
  }

  private mutating func placeShaPill(into strip: inout Strip, font: NSFont) {
    let typeset = ZoneTextLayout.typeset(
      ZoneStyledText([(value.shortSha, ZoneTextStyle(font: font, color: Ink.textPrimary))]),
      width: .greatestFiniteMagnitude)
    let textWidth = typeset.lines.first?.width ?? PrCommentStyle.width(value.shortSha, font)
    let padX = Size.editorCommitOverviewShaPadX
    let pillWidth = padX * 2 + ceil(textWidth)
    guard let left = strip.take(pillWidth) else { return }
    strip.elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: left, y: 0, width: pillWidth, height: strip.height),
          radius: .init(Size.editorCommitOverviewShaRadius),
          fill: Ink.surfaceInk.withAlphaComponent(Theme.Opacity.editorCommitOverviewShaGround))))
    if !typeset.lines.isEmpty {
      let baseline = PrCommentStyle.baseline(top: 0, height: strip.height, font: font)
      texts.append(
        ZoneText(
          id: "sha", typeset: typeset,
          origins: typeset.lines.indices.map { _ in CGPoint(x: left + padX, y: baseline) }))
    }
  }

  private mutating func placeTitle() {
    let font = Fonts.editorCommitOverviewTitle
    let lineHeight = (font.pointSize * Fonts.editorCommitOverviewTitleLineHeight).rounded()
    let typeset = ZoneTextLayout.typeset(
      ZoneStyledText([
        (
          value.subject,
          ZoneTextStyle(
            font: font, color: Ink.textPrimary, kern: Fonts.editorCommitOverviewTitleTracking)
        )
      ]),
      width: width)
    placeSelectable(id: "title", typeset: typeset, font: font, lineHeight: lineHeight)
  }

  private mutating func placeBody() {
    let normalized =
      value.body.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let font = Fonts.editorCommitOverviewBody
    let lineHeight = (font.pointSize * Fonts.editorCommitOverviewBodyLineHeight).rounded()
    let typeset = ZoneTextLayout.typeset(
      ZoneStyledText([(normalized, ZoneTextStyle(font: font, color: Ink.textSecondary))]),
      width: width)
    placeSelectable(id: "body", typeset: typeset, font: font, lineHeight: lineHeight)
  }

  private mutating func placeSelectable(
    id: String, typeset: ZoneTypeset, font: NSFont, lineHeight: CGFloat
  ) {
    if !typeset.lines.isEmpty {
      let startY = y
      texts.append(
        ZoneText(
          id: id, typeset: typeset,
          origins: typeset.lines.indices.map {
            CGPoint(
              x: 0,
              y: PrCommentStyle.baseline(
                top: startY + CGFloat($0) * lineHeight, height: lineHeight, font: font))
          }))
    }
    y += CGFloat(max(1, typeset.lines.count)) * lineHeight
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

    switch value.state {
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
