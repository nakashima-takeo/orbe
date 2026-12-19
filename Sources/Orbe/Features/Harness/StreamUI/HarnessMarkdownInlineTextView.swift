import AppKit
import SwiftUI

/// 描画時にインラインコードの連続ランを識別する `TextAttribute`。
struct HarnessInlineCodeAttribute: TextAttribute {
  let chipId: Int
}

/// リンク下線を描画するランを識別する `TextAttribute`（リンク内コードランには付けない）。
struct HarnessLinkAttribute: TextAttribute {
  let linkId: Int
}

/// 境界 `kern` を付与した末尾 1 文字ランへ共通付与する `TextAttribute`。
/// CoreText / SwiftUI `Text` は行中・折り返し行末・末尾のいずれでも `typographicBounds` に `kern` を含めるため、
/// チップ右端・リンク下線右端・キャレット起点はいずれもこの属性値を差し引いて厳密な文字右端を求める。
struct HarnessBoundaryKernAttribute: TextAttribute {
  let kern: CGFloat
}

/// 境界 `kern` 計算済みの 1 インライン描画片。
struct HarnessInlineSegment: Equatable {
  let text: String
  let style: HarnessMarkdownInlineStyle
  let link: URL?
  let chipId: Int?
  let linkId: Int?
  let trailingKern: CGFloat
}

/// フォント実測空白幅から 6 種のインラインコード隣接パターンの境界 `kern` を解く純関数群。
enum HarnessInlineCodeSpacing {
  static let chipPadX = Theme.Layout.harnessMdInlineCodePadX
  static let chipOuterGap = Theme.Layout.harnessMdInlineCodeOuterGap
  static let singleGap = chipPadX + chipOuterGap
  static let doubleGap = chipPadX * 2 + chipOuterGap

  static func characterWidth(_ character: Character, font: NSFont) -> CGFloat {
    (String(character) as NSString).size(withAttributes: [.font: font]).width
  }

  /// `[HarnessMarkdownInlineRun]` を境界 `kern` 付きの描画セグメント列へ展開する。
  /// `\n` 境界には `kern` を付与しない。
  static func buildSegments(
    from rawRuns: [HarnessMarkdownInlineRun],
    baseFont: NSFont
  ) -> [HarnessInlineSegment] {
    let runs = rawRuns.filter { !$0.text.isEmpty }
    guard !runs.isEmpty else { return [] }
    let spaceWidth = characterWidth(" ", font: baseFont)
    let kerns = computeTrailingKerns(for: runs, baseFont: baseFont, spaceWidth: spaceWidth)

    var segments: [HarnessInlineSegment] = []
    segments.reserveCapacity(runs.count * 2)
    var nextChipId = 0
    var nextLinkId = 0
    for (index, run) in runs.enumerated() {
      let isCode = run.style.contains(.code)
      let chipId: Int? = isCode ? nextChipId : nil
      if isCode { nextChipId += 1 }
      let linkId: Int? = (!isCode && run.link != nil) ? nextLinkId : nil
      if linkId != nil { nextLinkId += 1 }

      let kern = kerns[index]
      if kern > 0, run.text.count > 1 {
        let head = String(run.text.dropLast())
        let tail = String(run.text.suffix(1))
        segments.append(
          HarnessInlineSegment(
            text: head, style: run.style, link: run.link,
            chipId: chipId, linkId: linkId, trailingKern: 0))
        segments.append(
          HarnessInlineSegment(
            text: tail, style: run.style, link: run.link,
            chipId: chipId, linkId: linkId, trailingKern: kern))
      } else {
        segments.append(
          HarnessInlineSegment(
            text: run.text, style: run.style, link: run.link,
            chipId: chipId, linkId: linkId, trailingKern: kern))
      }
    }
    return segments
  }

  private static func computeTrailingKerns(
    for runs: [HarnessMarkdownInlineRun],
    baseFont: NSFont,
    spaceWidth: CGFloat
  ) -> [CGFloat] {
    var kerns = Array(repeating: CGFloat(0), count: runs.count)
    guard runs.count >= 2 else { return kerns }
    for index in 0..<(runs.count - 1) {
      let current = runs[index]
      let next = runs[index + 1]
      guard let lastChar = current.text.last, let firstChar = next.text.first,
        !lastChar.isNewline, !firstChar.isNewline
      else { continue }

      let currentIsCode = current.style.contains(.code)
      let nextIsCode = next.style.contains(.code)

      if !currentIsCode, nextIsCode {
        if isSingleHorizontalSpace(current.text), index > 0,
          runs[index - 1].style.contains(.code),
          !(runs[index - 1].text.last?.isNewline ?? true)
        {
          // コード → 空白 1 文字 → コード: 余剰を均等配分（後半分を空白へ）。
          let w = lastChar == " " ? spaceWidth : characterWidth(lastChar, font: baseFont)
          kerns[index] = max(0, doubleGap - w) / 2
        } else if lastChar.isWhitespace {
          let w = lastChar == " " ? spaceWidth : characterWidth(lastChar, font: baseFont)
          kerns[index] = max(0, singleGap - w)
        } else {
          kerns[index] = singleGap
        }
      } else if currentIsCode, !nextIsCode {
        if isSingleHorizontalSpace(next.text), index + 2 < runs.count,
          runs[index + 2].style.contains(.code),
          !(runs[index + 2].text.first?.isNewline ?? true)
        {
          // コード → 空白 1 文字 → コード: 余剰を均等配分（前半分を前コード末尾へ）。
          let w = firstChar == " " ? spaceWidth : characterWidth(firstChar, font: baseFont)
          kerns[index] = max(0, doubleGap - w) / 2
        } else if firstChar.isWhitespace {
          let w = firstChar == " " ? spaceWidth : characterWidth(firstChar, font: baseFont)
          kerns[index] = max(0, singleGap - w)
        } else {
          kerns[index] = singleGap
        }
      } else if currentIsCode, nextIsCode {
        kerns[index] = doubleGap
      }
    }
    return kerns
  }

  private static func isSingleHorizontalSpace(_ text: String) -> Bool {
    text.count == 1 && text.first.map { $0.isWhitespace && !$0.isNewline } == true
  }
}

/// インラインコードチップ・常時リンク下線・生成中キャレットを 1 パスで描く `TextRenderer`。
/// SwiftUI の `displayPadding` はレイアウト折り返し幅や右揃え位置にも加算されてしまうため既定（0）のままにし、
/// チップ余白・キャレットはテキスト境界の外側へ直接描く。
struct HarnessMarkdownTextRenderer: TextRenderer {
  let isCaretVisible: Bool

  private static let chipPadX = Theme.Layout.harnessMdInlineCodePadX
  private static let chipPadY = Theme.Layout.harnessMdInlineCodePadY
  private static let chipRadius = Theme.Layout.harnessMdInlineCodeRadius

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout {
      drawCodeChips(in: line, context: &context)
      context.draw(line)
      drawLinkUnderlines(in: line, context: &context)
    }
    if isCaretVisible, let lastLine = layout.last {
      drawCaret(after: lastLine, context: &context)
    }
  }

  private func drawCodeChips(in line: Text.Layout.Line, context: inout GraphicsContext) {
    let runs = Array(line)
    var index = 0
    while index < runs.count {
      guard let chipId = runs[index][HarnessInlineCodeAttribute.self]?.chipId else {
        index += 1
        continue
      }
      var end = index + 1
      while end < runs.count, runs[end][HarnessInlineCodeAttribute.self]?.chipId == chipId {
        end += 1
      }
      let firstRect = runs[index].typographicBounds.rect
      let lastRun = runs[end - 1]
      let lastRect = lastRun.typographicBounds.rect
      let kern = lastRun[HarnessBoundaryKernAttribute.self]?.kern ?? 0
      let minX = firstRect.minX
      let maxX = max(minX, lastRect.maxX - kern)
      var minY = firstRect.minY
      var maxY = firstRect.maxY
      for runIndex in (index + 1)..<end {
        let r = runs[runIndex].typographicBounds.rect
        minY = min(minY, r.minY)
        maxY = max(maxY, r.maxY)
      }
      let chipRect = CGRect(
        x: minX - Self.chipPadX,
        y: minY - Self.chipPadY,
        width: (maxX - minX) + Self.chipPadX * 2,
        height: (maxY - minY) + Self.chipPadY * 2
      )
      context.fill(
        Path(roundedRect: chipRect, cornerRadius: Self.chipRadius),
        with: .color(Color.theme.harnessMdInlineCodeBg)
      )
      let inset = Theme.Stroke.hairline / 2
      let borderRect = chipRect.insetBy(dx: inset, dy: inset)
      context.stroke(
        Path(roundedRect: borderRect, cornerRadius: max(0, Self.chipRadius - inset)),
        with: .color(Color.theme.harnessMdInlineCodeBorder),
        lineWidth: Theme.Stroke.hairline
      )
      index = end
    }
  }

  private func drawLinkUnderlines(in line: Text.Layout.Line, context: inout GraphicsContext) {
    let runs = Array(line)
    let underlineY = line.typographicBounds.origin.y + Theme.Layout.harnessMdLinkUnderlineOffset
    var index = 0
    while index < runs.count {
      guard let linkId = runs[index][HarnessLinkAttribute.self]?.linkId else {
        index += 1
        continue
      }
      var end = index + 1
      while end < runs.count, runs[end][HarnessLinkAttribute.self]?.linkId == linkId {
        end += 1
      }
      let minX = runs[index].typographicBounds.rect.minX
      let lastRun = runs[end - 1]
      let kern = lastRun[HarnessBoundaryKernAttribute.self]?.kern ?? 0
      let maxX = max(minX, lastRun.typographicBounds.rect.maxX - kern)
      if maxX > minX {
        context.fill(
          Path(
            CGRect(
              x: minX, y: underlineY, width: maxX - minX, height: Theme.Stroke.hairline)),
          with: .color(Color.theme.harnessMdLinkUnderline)
        )
      }
      index = end
    }
  }

  private func drawCaret(after line: Text.Layout.Line, context: inout GraphicsContext) {
    let bounds = line.typographicBounds
    let trailingX: CGFloat
    if let lastRun = Array(line).last {
      let kern = lastRun[HarnessBoundaryKernAttribute.self]?.kern ?? 0
      let chipTail = lastRun[HarnessInlineCodeAttribute.self] != nil ? Self.chipPadX : 0
      trailingX = max(bounds.origin.x, lastRun.typographicBounds.rect.maxX - kern) + chipTail
    } else {
      trailingX = bounds.origin.x + bounds.width
    }
    let height = Theme.Layout.harnessStreamCaretHeight
    let centerY = bounds.origin.y - (bounds.ascent - bounds.descent) / 2
    let rect = CGRect(
      x: trailingX + Theme.Layout.harnessStreamCaretLeadingGap,
      y: centerY - height / 2,
      width: Theme.Layout.harnessStreamCaretWidth,
      height: height
    )
    context.fill(
      Path(roundedRect: rect, cornerRadius: Theme.Layout.harnessStreamCaretRadius),
      with: .color(Color.theme.stateWorking)
    )
  }
}

/// ハーネス Markdown のインラインラン列を描画する SwiftUI ビュー（選択コピー・リンク・電紫コードチップ・キャレット対応）。
struct HarnessMarkdownInlineTextView: View {
  let runs: [HarnessMarkdownInlineRun]
  let baseFont: NSFont
  let lineHeight: CGFloat
  var tracking: CGFloat = 0
  var baseColor: NSColor = Theme.Color.textPrimary
  var alignment: TextAlignment = .leading
  var usesMonospacedDigits = false
  var caret: HarnessStreamingCaret?

  var body: some View {
    let extra = baseFont.extraLeading(lineHeight: lineHeight)
    let segments = HarnessInlineCodeSpacing.buildSegments(from: runs, baseFont: effectiveBaseFont)
    if segments.isEmpty {
      if let caret {
        HarnessStreamingCaretBar(caret: caret)
          .padding(.vertical, extra / 2)
      }
    } else {
      let textView = buildMergedText(from: segments)
        .lineSpacing(extra)
        .multilineTextAlignment(alignment)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, extra / 2)
      Group {
        if let caret {
          HarnessStreamingCaretTimeline(caret: caret) { visible in
            textView.textRenderer(HarnessMarkdownTextRenderer(isCaretVisible: visible))
          }
        } else {
          textView.textRenderer(HarnessMarkdownTextRenderer(isCaretVisible: false))
        }
      }
      .textSelection(.enabled)
    }
  }

  private var effectiveBaseFont: NSFont {
    guard usesMonospacedDigits else { return baseFont }
    let weight: NSFont.Weight = isSemibold(baseFont) ? .semibold : .regular
    return NSFont.monospacedDigitSystemFont(ofSize: baseFont.pointSize, weight: weight)
  }

  private func buildMergedText(from segments: [HarnessInlineSegment]) -> Text {
    let pieces = segments.map(makeSegmentText)
    return mergeBalanced(pieces[...])
  }

  private func mergeBalanced(_ slice: ArraySlice<Text>) -> Text {
    guard let first = slice.first else { return Text(verbatim: "") }
    if slice.count == 1 { return first }
    let mid = slice.startIndex + slice.count / 2
    let left = mergeBalanced(slice[slice.startIndex..<mid])
    let right = mergeBalanced(slice[mid..<slice.endIndex])
    return Text("\(left)\(right)")
  }

  private func makeSegmentText(_ segment: HarnessInlineSegment) -> Text {
    var attributed = AttributedString(segment.text)
    attributed.font = resolvedFont(for: segment.style)
    attributed.foregroundColor = Color(nsColor: resolvedColor(for: segment))
    if segment.style.contains(.strikethrough) {
      attributed.strikethroughStyle = .single
    }
    if let link = segment.link {
      attributed.link = link
    }
    if segment.trailingKern > 0 {
      attributed.kern = segment.trailingKern
    } else if tracking != 0, !segment.style.contains(.code) {
      attributed.kern = tracking
    }
    var piece = Text(attributed)
    if let chipId = segment.chipId {
      piece = piece.customAttribute(HarnessInlineCodeAttribute(chipId: chipId))
    }
    if let linkId = segment.linkId {
      piece = piece.customAttribute(HarnessLinkAttribute(linkId: linkId))
    }
    if segment.trailingKern > 0 {
      piece = piece.customAttribute(HarnessBoundaryKernAttribute(kern: segment.trailingKern))
    }
    return piece
  }

  private func resolvedFont(for style: HarnessMarkdownInlineStyle) -> Font {
    if style.contains(.code) {
      return Font(Theme.Typography.harnessMdInlineCode as CTFont)
    }
    let size = baseFont.pointSize
    let isStrong = style.contains(.strong) || isSemibold(baseFont)
    if style.contains(.emphasis) {
      // 日本語（Hiragino Sans）には斜体書体が存在しないため、約 12° の合成斜体で和欧を揃える。
      let nsWeight: NSFont.Weight = isStrong ? .bold : .regular
      let base =
        usesMonospacedDigits
        ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: nsWeight)
        : NSFont.systemFont(ofSize: size, weight: nsWeight)
      var matrix = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0)
      let oblique = CTFontCreateCopyWithAttributes(base as CTFont, size, &matrix, nil)
      return Font(oblique)
    }
    let weight: Font.Weight = isStrong ? .semibold : .regular
    let font = Font.system(size: size, weight: weight)
    return usesMonospacedDigits ? font.monospacedDigit() : font
  }

  private func resolvedColor(for segment: HarnessInlineSegment) -> NSColor {
    if segment.style.contains(.code) || segment.link != nil {
      return Theme.Color.accentBright
    }
    if segment.style.contains(.strikethrough) {
      return Theme.Color.textMuted
    }
    return baseColor
  }

  private func isSemibold(_ font: NSFont) -> Bool {
    let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
    let weight = (traits?[.weight] as? CGFloat) ?? 0
    return weight >= NSFont.Weight.semibold.rawValue - 0.05
  }
}
