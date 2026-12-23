import AppKit
import OrbeEditorCore

private typealias Size = Theme.Layout
private typealias Ink = Theme.Color
private typealias Fonts = Theme.Typography

/// コメントの本文を本文の幅で組んだもの——組んだ本文の字と提案の段の材料（同じコメントでも、本文が変わるか、提案の段を持つ本文で
/// 材料が変われば組み直す）と、本文の層（原点は本文の左上）と、層の高さと、リンクの行き先（本文の中のリンクの押せる場所の
/// 通し番号 → URL）。裏のスレッドで組み、main へ渡す。材料が無ければ（PR の説明）、提案の段をコードブロックとして組む。
struct PrCommentBody: Sendable {
  /// 提案の段を組む材料（スレッドごと）——最初の行の番号（スレッドの範囲の始まりの行。スレッドが新しい側の行に付いて
  /// いなければ nil で、行番号の列を出さない）と、頭の文言の言語。
  struct Suggestion: Sendable, Equatable {
    var line: Int?
    var language: Language
  }

  let source: String
  /// 組んだときの提案の段の材料（無ければ、提案の段をコードブロックとして組んだ）。
  let suggestion: Suggestion?
  /// 本文に提案の段がある（材料が変われば組み直す）。
  let hasSuggestions: Bool
  /// 変換した段が 1 つも無い（空文字や HTML のコメントと空白だけ）。
  let isEmpty: Bool
  let layer: ZoneLayer
  let height: CGFloat
  let links: [Int: URL]

  /// 本文の行の高さ（字 12・行高 1.6）。
  static let lineHeight = Fonts.editorPrThreadBody.pointSize * Fonts.editorPrThreadBodyLineHeight

  /// コメント `comment` の本文 `source` を段に変換し、本文の幅 `width` で段を組んで層にする（純関数。どのスレッドからも
  /// 呼べる）。段の列は字 12・行高 1.6・段の間 6 で、引用の線は、次の段が同じ引用の線を持てば段の間も引く。提案の段は
  /// 材料 `suggestion` で組み、材料が無ければコードブロックとして組む。仕事は本文の長さに比例する。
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

  /// 本文 `source` を、提案の段の材料 `suggestion` で組んだものか（違えば組み直す）。
  func matches(_ source: String, _ suggestion: Suggestion?) -> Bool {
    self.source == source && (!hasSuggestions || self.suggestion == suggestion)
  }

  /// 段の字の左端の、本文の左端からの距離（字下げと、コードブロックの左の余白）。
  static func textLeft(of block: PrCommentBlock) -> CGFloat {
    block.indent + (block.kind == .code ? Size.editorPrBodyCodePad : 0)
  }

  /// 本文の幅 `width` で、段の字を折り返す幅（字下げと、コードブロックの左右の余白を除く）。
  static func wrapWidth(of block: PrCommentBlock, in width: CGFloat) -> CGFloat {
    max(1, width - block.indent - (block.kind == .code ? Size.editorPrBodyCodePad * 2 : 0))
  }

  /// 提案の段の、字の左端の、段の左端からの距離——行番号の列（`numbered` のときだけ）と ＋ の列の幅。
  static func suggestionTextLeft(numbered: Bool) -> CGFloat {
    (numbered ? Size.editorPrSuggestionNumber : 0) + Size.editorPrSuggestionSign
  }
}

/// 本文の選べる文のまとまりの id——コメントの id と、本文の中の段の番号。
struct PrCommentTextID: Hashable {
  let comment: String
  let block: Int
}

/// 本文の層の要素と選べる文を積む（座標は本文の左上から）。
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

  /// 段 `block`（`index` 番目）を上端 `y` に置き、高さを返す。`next` は次の段の引用の線。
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

  /// 字の段かコードの段 `block`（`index` 番目）を上端 `y` に置き、高さを返す。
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

  /// 提案の段 `block`（`index` 番目）を上端 `y` に置き、高さを返す——枠（角丸 8・枠 1）の中に、頭（高さ 24 の「提案」）と、
  /// 直した後の行（行の高さ 18・追加の地。行番号の列と ＋ の列は、折り返した行の最初の段にだけ出す）。行番号の列は、提案の
  /// 最初の行の番号が在るときだけ出す。行を消す提案（`deletes`）は、頭（「提案: 行を削除」）だけの枠。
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

  /// 提案の段の頭を `band` に置く。直した後の行が続く提案は「提案」（上の 2 角だけ枠の角丸）、行を消す提案（`deletes`）は
  /// 「提案: 行を削除」（頭だけの枠なので、4 角とも枠の角丸）。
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

  /// 提案の行の頭——行番号 `line`（在れば。列の幅 40・右寄せ・右の余白 8）と ＋（列の幅 20・中央）を、段の左端 `left` から
  /// 基線 `baseline` に置く。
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

  /// 段の見え方ごとの飾り——インラインコードの地（余白込み・角丸 3）、取り消し線、リンクの押せる場所。飾る見え方だけを文の
  /// 位置の順に並べ、行ごとに、行の範囲に重なる見え方だけを引く（仕事は行の数と飾る見え方の数の和に比例する）。行 `row` の
  /// 上端は `tops[row]`、基線は `baselines[row]`、字の左端は `left`。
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

  /// 行の字の左端・上端・基線。
  private struct Row {
    let left: CGFloat
    let top: CGFloat
    let baseline: CGFloat
  }

  /// 見え方 `index`（見え方 `style`）の地の x 範囲 `spans` に、行 `row` でのその見え方の飾りを置く。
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
