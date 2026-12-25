import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

struct PrCommentBody: Sendable {
  struct Suggestion: Sendable, Equatable {
    var line: Int?
    var language: Language
  }

  let source: String
  let suggestion: Suggestion?
  let hasSuggestions: Bool
  let isEmpty: Bool
  let layer: ZoneLayer
  let height: CGFloat
  let links: [Int: URL]

  static let lineHeight = Fonts.editorPrThreadBody.pointSize * Fonts.editorPrThreadBodyLineHeight

  static func make(
    _ source: String, comment: String, suggestion: Suggestion?, width: CGFloat
  ) -> PrCommentBody {
    var parts = Parts(comment: comment, suggestion: suggestion, width: width)
    let blocks = PrCommentMarkdown.blocks(source)
    let hasSuggestions = blocks.contains(where: \.kind.isSuggestion)
    var y: CGFloat = 0
    for (index, block) in blocks.enumerated() {
      if index > 0 { y += Size.editorPrBodyBlockGap }
      let next = index + 1 < blocks.count ? blocks[index + 1].quoteBars : []
      y += parts.add(block, index: index, top: y, joining: next)
    }
    return PrCommentBody(
      source: source, suggestion: suggestion, hasSuggestions: hasSuggestions,
      isEmpty: blocks.isEmpty, layer: ZoneLayer(elements: parts.elements, texts: parts.texts),
      height: y, links: parts.links)
  }

  func matches(_ source: String, _ suggestion: Suggestion?) -> Bool {
    self.source == source && (!hasSuggestions || self.suggestion == suggestion)
  }

  static func textLeft(of block: PrCommentBlock) -> CGFloat {
    block.indent + (block.kind == .code ? Size.editorPrBodyCodePad : 0)
  }

  static func wrapWidth(of block: PrCommentBlock, in width: CGFloat) -> CGFloat {
    max(1, width - block.indent - (block.kind == .code ? Size.editorPrBodyCodePad * 2 : 0))
  }

  static func suggestionTextLeft(numbered: Bool) -> CGFloat {
    (numbered ? Size.editorPrSuggestionNumber : 0) + Size.editorPrSuggestionSign
  }
}

struct PrCommentTextID: Hashable {
  let comment: String
  let block: Int
}

private struct Parts {
  let comment: String
  let suggestion: PrCommentBody.Suggestion?
  let width: CGFloat
  var elements: [ZoneElement] = []
  var texts: [ZoneText] = []
  var links: [Int: URL] = [:]

  init(comment: String, suggestion: PrCommentBody.Suggestion?, width: CGFloat) {
    self.comment = comment
    self.suggestion = suggestion
    self.width = width
  }

  mutating func add(
    _ block: PrCommentBlock, index: Int, top y: CGFloat, joining next: [PrCommentBlock.QuoteBar]
  ) -> CGFloat {
    let height: CGFloat
    if case .suggestion(let deletes) = block.kind, let suggestion {
      height = self.suggestion(block, deletes: deletes, index: index, top: y, suggestion)
    } else {
      var block = block
      if block.kind.isSuggestion { block.kind = .code }
      height = text(block, index: index, top: y)
    }
    for bar in block.quoteBars {
      let joins = next.contains(bar)
      elements.append(
        .box(
          ZoneBox(
            frame: CGRect(
              x: bar.x, y: y, width: Size.editorPrBodyQuoteBar,
              height: height + (joins ? Size.editorPrBodyBlockGap : 0)),
            fill: EditorStyle.hairline(0.12))))
    }
    return height
  }

  private mutating func text(_ block: PrCommentBlock, index: Int, top y: CGFloat) -> CGFloat {
    let lineHeight = PrCommentBody.lineHeight
    let typeset = ZoneTextLayout.typeset(
      block.text, width: PrCommentBody.wrapWidth(of: block, in: width))
    let pad = block.kind == .code ? Size.editorPrBodyCodePad : 0
    let height = CGFloat(max(1, typeset.lines.count)) * lineHeight + pad * 2
    if block.kind == .code {
      elements.append(
        .box(
          ZoneBox(
            frame: CGRect(
              x: block.indent, y: y, width: max(0, width - block.indent), height: height),
            radius: .init(Size.editorPrBodyCodeRadius), fill: EditorStyle.sunk(0.35))))
    }
    let font = Fonts.editorPrThreadBody
    for marker in block.markers {
      elements.append(
        .text(
          ZoneTextLine(
            origin: CGPoint(
              x: marker.x,
              y: PrCommentStyle.baseline(top: y + pad, height: lineHeight, font: font)),
            runs: [ZoneTextRun(marker.text, font: font, color: Ink.editorMuted)])))
    }
    let left = PrCommentBody.textLeft(of: block)
    let tops = typeset.lines.indices.map { y + pad + CGFloat($0) * lineHeight }
    let baselines = tops.map { PrCommentStyle.baseline(top: $0, height: lineHeight, font: font) }
    decorate(typeset, block, left: left, tops: tops, baselines: baselines)
    texts.append(
      ZoneText(
        id: PrCommentTextID(comment: comment, block: index), typeset: typeset,
        origins: baselines.map { CGPoint(x: left, y: $0) }))
    return height
  }

  private mutating func suggestion(
    _ block: PrCommentBlock, deletes: Bool, index: Int, top y: CGFloat,
    _ suggestion: PrCommentBody.Suggestion
  ) -> CGFloat {
    let head = Size.editorPrSuggestionHead
    let lineHeight = Size.editorPrSuggestionLine
    let frame = CGRect(x: block.indent, y: y, width: max(0, width - block.indent), height: 0)
    let textLeft = PrCommentBody.suggestionTextLeft(numbered: suggestion.line != nil)
    let source = block.text.string as NSString
    let typeset =
      deletes
      ? nil
      : ZoneTextLayout.typeset(
        block.text, width: max(1, frame.width - textLeft - Size.editorPrBodyCodePad))
    let rows = typeset?.lines ?? []
    let height = head + CGFloat(rows.count) * lineHeight
    let radius = Size.editorPrSuggestionRadius
    suggestionHead(
      CGRect(x: frame.minX, y: y, width: frame.width, height: head), deletes: deletes,
      language: suggestion.language)
    if let typeset {
      elements.append(
        .box(
          ZoneBox(
            frame: CGRect(
              x: frame.minX, y: y + head, width: frame.width,
              height: CGFloat(rows.count) * lineHeight),
            radius: .init(top: 0, bottom: radius), fill: Ink.editorPrSuggestionRow)))
      let font = Fonts.editorPrThreadCode
      let tops = rows.indices.map { y + head + CGFloat($0) * lineHeight }
      let baselines = tops.map { PrCommentStyle.baseline(top: $0, height: lineHeight, font: font) }
      var line = suggestion.line
      for (row, typesetLine) in rows.enumerated() {
        let start = typesetLine.range.location
        guard start == 0 || source.character(at: start - 1) == 0x0A else { continue }
        gutter(line: line, left: frame.minX, baseline: baselines[row])
        line = line.map { $0 + 1 }
      }
      texts.append(
        ZoneText(
          id: PrCommentTextID(comment: comment, block: index), typeset: typeset,
          origins: baselines.map { CGPoint(x: frame.minX + textLeft, y: $0) }))
    }
    let border = EditorStyle.hairline(Theme.Opacity.editorPrSuggestionBorder)
    elements.append(
      .box(
        ZoneBox(
          frame: CGRect(x: frame.minX, y: y, width: frame.width, height: height),
          radius: .init(radius), stroke: .init(color: border, width: 1))))
    return height
  }

  private mutating func suggestionHead(_ band: CGRect, deletes: Bool, language: Language) {
    let radius = Size.editorPrSuggestionRadius
    elements.append(
      .box(
        ZoneBox(
          frame: band, radius: .init(top: radius, bottom: deletes ? radius : 0),
          fill: EditorStyle.fill(Theme.Opacity.editorPrSuggestionHead))))
    let font = Fonts.editorPrSuggestionHead
    elements.append(
      .text(
        ZoneTextLine(
          origin: CGPoint(
            x: band.minX + Size.editorPrSuggestionHeadPadX,
            y: PrCommentStyle.baseline(top: band.minY, height: band.height, font: font)),
          runs: [
            ZoneTextRun(
              L10n.string(
                deletes ? .editorPrSuggestionDelete : .editorPrSuggestion, language),
              font: font, color: Ink.editorMuted)
          ])))
  }

  private mutating func gutter(line: Int?, left: CGFloat, baseline: CGFloat) {
    var x = left
    if let line {
      let font = Fonts.editorLineNumber
      let run = ZoneTextRun("\(line)", font: font, color: Ink.editorLineNumber)
      x += Size.editorPrSuggestionNumber
      elements.append(
        .text(
          ZoneTextLine(
            origin: CGPoint(
              x: x - Size.editorPrSuggestionNumberPad - ZoneTextLayout.width([run]), y: baseline),
            runs: [run])))
    }
    let sign = ZoneTextRun("+", font: Fonts.editorPrThreadCode, color: Ink.diffAdded)
    elements.append(
      .text(
        ZoneTextLine(
          origin: CGPoint(
            x: x + (Size.editorPrSuggestionSign - ZoneTextLayout.width([sign])) / 2, y: baseline),
          runs: [sign])))
  }

  private mutating func decorate(
    _ typeset: ZoneTypeset, _ block: PrCommentBlock, left: CGFloat, tops: [CGFloat],
    baselines: [CGFloat]
  ) {
    var decorated: [(style: Int, range: Range<Int>)] = []
    var end = 0
    for (index, style) in typeset.content.styles.enumerated() {
      let start = end
      end += style.length
      guard start < end,
        style.leadingPadding > 0 || block.strikes.contains(index) || block.links[index] != nil
      else { continue }
      decorated.append((index, start..<end))
    }
    var first = 0
    for (row, line) in typeset.lines.enumerated() {
      let lower = line.range.location
      let upper = NSMaxRange(line.range)
      while first < decorated.count, decorated[first].range.upperBound <= lower { first += 1 }
      var next = first
      while next < decorated.count, decorated[next].range.lowerBound < upper {
        let style = decorated[next].style
        decorate(
          line.spans(of: style), style: style, block,
          at: Row(left: left, top: tops[row], baseline: baselines[row]),
          typeset.content.styles[style])
        next += 1
      }
    }
  }

  private struct Row {
    let left: CGFloat
    let top: CGFloat
    let baseline: CGFloat
  }

  private mutating func decorate(
    _ spans: [Range<CGFloat>], style index: Int, _ block: PrCommentBlock, at row: Row,
    _ style: ZoneTextStyle
  ) {
    let (left, top, baseline) = (row.left, row.top, row.baseline)
    guard !spans.isEmpty else { return }
    let mono = Fonts.editorPrThreadCode
    if style.leadingPadding > 0 {
      for span in spans {
        elements.append(
          .box(
            ZoneBox(
              frame: CGRect(
                x: left + span.lowerBound, y: baseline - mono.ascender - 1,
                width: span.upperBound - span.lowerBound,
                height: mono.ascender - mono.descender + 2),
              radius: .init(Size.editorPrInlineCodeRadius), fill: Ink.editorPrInlineCode)))
      }
    }
    if block.strikes.contains(index) {
      let y = baseline - CTFontGetXHeight(style.font) / 2
      for span in spans {
        elements.append(
          .box(
            ZoneBox(
              frame: CGRect(
                x: left + span.lowerBound, y: y - 0.5, width: span.upperBound - span.lowerBound,
                height: 1), fill: style.color)))
      }
    }
    if let url = block.links[index] {
      for span in spans {
        let id = links.count
        links[id] = url
        elements.append(
          .button(
            ZoneButton(
              id: PrCommentControl.link(comment: comment, index: id),
              frame: CGRect(
                x: left + span.lowerBound, y: top, width: span.upperBound - span.lowerBound,
                height: PrCommentBody.lineHeight),
              linkPreview: url.absoluteString)))
      }
    }
  }
}
