import AppKit
import SwiftUI

/// 境界 `kern` 計算済みの 1 インライン描画片。
struct HarnessInlineSegment: Equatable {
  let text: String
  let style: HarnessMarkdownInlineStyle
  let link: URL?
  let chipId: Int?
  let linkGroupId: Int?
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
    var nextLinkGroupId = 0
    var activeLink: (url: URL, groupId: Int)?
    for (index, run) in runs.enumerated() {
      let isCode = run.style.contains(.code)
      let chipId: Int? = isCode ? nextChipId : nil
      if isCode { nextChipId += 1 }
      let linkGroupId: Int?
      if let url = run.link {
        if let active = activeLink, active.url == url {
          linkGroupId = active.groupId
        } else {
          let groupId = nextLinkGroupId
          nextLinkGroupId += 1
          activeLink = (url, groupId)
          linkGroupId = groupId
        }
      } else {
        activeLink = nil
        linkGroupId = nil
      }

      let kern = kerns[index]
      if kern > 0, run.text.count > 1 {
        let head = String(run.text.dropLast())
        let tail = String(run.text.suffix(1))
        segments.append(
          HarnessInlineSegment(
            text: head, style: run.style, link: run.link,
            chipId: chipId, linkGroupId: linkGroupId, trailingKern: 0))
        segments.append(
          HarnessInlineSegment(
            text: tail, style: run.style, link: run.link,
            chipId: chipId, linkGroupId: linkGroupId, trailingKern: kern))
      } else {
        segments.append(
          HarnessInlineSegment(
            text: run.text, style: run.style, link: run.link,
            chipId: chipId, linkGroupId: linkGroupId, trailingKern: kern))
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

  @Environment(\.harnessLinkHoverController) private var hoverController
  @State private var hitStorage = HarnessLinkHitStorage()
  @State private var hoverItemState = HarnessLinkHoverItemState()

  var body: some View {
    let extra = baseFont.extraLeading(lineHeight: lineHeight)
    let segments = HarnessInlineCodeSpacing.buildSegments(from: runs, baseFont: effectiveBaseFont)
    if segments.isEmpty {
      if let caret {
        HarnessStreamingCaretBar(caret: caret)
          .padding(.vertical, extra / 2)
      }
    } else {
      let hasLinks = segments.contains { $0.linkGroupId != nil }
      let textView = buildMergedText(from: segments)
        .lineSpacing(extra)
        .multilineTextAlignment(alignment)
        .fixedSize(horizontal: false, vertical: true)
        .background {
          if hasLinks, let hoverController {
            HarnessLinkHitAnchor(
              storage: hitStorage,
              itemState: hoverItemState,
              controller: hoverController)
          }
        }
        .padding(.vertical, extra / 2)
      HarnessMarkdownRenderedTextView(
        content: textView,
        caret: caret,
        itemState: hoverItemState,
        hitStorage: hasLinks && hoverController != nil ? hitStorage : nil,
        tracksHover: hasLinks && hoverController != nil)
    }
  }

  private static let strongWeight = fontWeight(of: Theme.Typography.harnessMdBodyStrong)

  private var effectiveBaseFont: NSFont {
    guard usesMonospacedDigits else { return baseFont }
    return NSFont.monospacedDigitSystemFont(
      ofSize: baseFont.pointSize, weight: Self.fontWeight(of: baseFont))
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
    if let linkGroupId = segment.linkGroupId, let link = segment.link {
      piece = piece.customAttribute(HarnessLinkAttribute(linkGroupId: linkGroupId, url: link))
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
    let base = resolvedNSFont(for: style)
    if style.contains(.emphasis) {
      // 日本語（Hiragino Sans）には斜体書体が存在しないため、約 12° の合成斜体で和欧を揃える。
      var matrix = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0)
      let oblique = CTFontCreateCopyWithAttributes(base as CTFont, base.pointSize, &matrix, nil)
      return Font(oblique)
    }
    return Font(base as CTFont)
  }

  private func resolvedNSFont(for style: HarnessMarkdownInlineStyle) -> NSFont {
    let baseWeight = Self.fontWeight(of: baseFont)
    let weight: NSFont.Weight =
      style.contains(.strong)
      ? NSFont.Weight(rawValue: max(baseWeight.rawValue, Self.strongWeight.rawValue))
      : baseWeight
    if usesMonospacedDigits {
      return NSFont.monospacedDigitSystemFont(ofSize: baseFont.pointSize, weight: weight)
    }
    if weight == baseWeight {
      return baseFont
    }
    return NSFont.systemFont(ofSize: baseFont.pointSize, weight: weight)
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

  private static func fontWeight(of font: NSFont) -> NSFont.Weight {
    let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
    return NSFont.Weight(rawValue: (traits?[.weight] as? CGFloat) ?? 0)
  }
}

/// ホバー下線強調の観測を末端の `textRenderer` 適用部だけに閉じ込め、親ブロックの `buildMergedText` を再評価させないサブビュー。
private struct HarnessMarkdownRenderedTextView<Content: View>: View {
  let content: Content
  let caret: HarnessStreamingCaret?
  let itemState: HarnessLinkHoverItemState
  let hitStorage: HarnessLinkHitStorage?
  let tracksHover: Bool

  var body: some View {
    let hoveredLinkGroupId = tracksHover ? itemState.hoveredLinkGroupId : nil
    Group {
      if let caret {
        HarnessStreamingCaretTimeline(caret: caret) { visible in
          content.textRenderer(
            HarnessMarkdownTextRenderer(
              isCaretVisible: visible,
              hoveredLinkGroupId: hoveredLinkGroupId,
              hitStorage: hitStorage))
        }
      } else {
        content.textRenderer(
          HarnessMarkdownTextRenderer(
            isCaretVisible: false,
            hoveredLinkGroupId: hoveredLinkGroupId,
            hitStorage: hitStorage))
      }
    }
    .textSelection(.enabled)
  }
}
