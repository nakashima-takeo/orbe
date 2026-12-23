import AppKit
import SwiftUI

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
  /// コードチップと隣の字の間に要る幅。
  static func singleGap(_ textMetrics: HarnessTextMetrics) -> CGFloat {
    textMetrics.length(
      Theme.Layout.harnessMdInlineCodePadX + Theme.Layout.harnessMdInlineCodeOuterGap)
  }

  /// 隣り合うコードチップの字の間に要る幅。
  static func doubleGap(_ textMetrics: HarnessTextMetrics) -> CGFloat {
    textMetrics.length(
      Theme.Layout.harnessMdInlineCodePadX * 2 + Theme.Layout.harnessMdInlineCodeOuterGap)
  }

  static func characterWidth(_ character: Character, font: NSFont) -> CGFloat {
    (String(character) as NSString).size(withAttributes: [.font: font]).width
  }

  /// `[HarnessMarkdownInlineRun]` を境界 `kern` 付きの描画セグメント列へ展開する。
  /// `\n` 境界には `kern` を付与しない。`run.linkId` が与えられていればそれを引き継ぎ、
  /// 単体テスト等で未採番のリンクランには衝突しない決定論的 ID を補う。
  static func buildSegments(
    from rawRuns: [HarnessMarkdownInlineRun],
    baseFont: NSFont,
    textMetrics: HarnessTextMetrics
  ) -> [HarnessInlineSegment] {
    let runs = rawRuns.filter { !$0.text.isEmpty }
    guard !runs.isEmpty else { return [] }
    let spaceWidth = characterWidth(" ", font: baseFont)
    let kerns = computeTrailingKerns(
      for: runs, baseFont: baseFont, spaceWidth: spaceWidth, textMetrics: textMetrics)

    var segments: [HarnessInlineSegment] = []
    segments.reserveCapacity(runs.count * 2)
    var nextChipId = 0
    var nextFallbackLinkId = (runs.compactMap(\.linkId).max() ?? -1) + 1
    for (index, run) in runs.enumerated() {
      let isCode = run.style.contains(.code)
      let chipId: Int? = isCode ? nextChipId : nil
      if isCode { nextChipId += 1 }
      let linkId: Int?
      if run.link != nil {
        if let assigned = run.linkId {
          linkId = assigned
        } else {
          linkId = nextFallbackLinkId
          nextFallbackLinkId += 1
        }
      } else {
        linkId = nil
      }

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
    spaceWidth: CGFloat,
    textMetrics: HarnessTextMetrics
  ) -> [CGFloat] {
    var kerns = Array(repeating: CGFloat(0), count: runs.count)
    guard runs.count >= 2 else { return kerns }
    let singleGap = singleGap(textMetrics)
    let doubleGap = doubleGap(textMetrics)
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

/// ハーネス Markdown のインラインラン列を描画するビュー（AppKit TextKit 1 選択コピー・リンクホバー・電紫コードチップ・キャレット対応）。
struct HarnessMarkdownInlineTextView: View {
  let runs: [HarnessMarkdownInlineRun]
  /// 倍率を掛けた後の書体。
  let baseFont: NSFont
  let lineHeight: CGFloat
  var tracking: CGFloat = 0
  var baseColor: NSColor = Theme.Color.textPrimary
  var alignment: TextAlignment = .leading
  var usesMonospacedDigits = false
  var caret: HarnessStreamingCaret?

  @Environment(\.harnessLinkHover) private var linkHoverController
  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    let font = effectiveBaseFont
    let targetLineHeight = font.pointSize * lineHeight
    let segments = HarnessInlineCodeSpacing.buildSegments(
      from: runs, baseFont: font, textMetrics: textMetrics)
    if segments.isEmpty {
      if let caret {
        HarnessStreamingCaretBar(caret: caret)
          .frame(height: targetLineHeight, alignment: .center)
      }
    } else {
      let endsWithCodeChip = segments.last?.chipId != nil
      let hasLinks = segments.contains { $0.link != nil && $0.linkId != nil }
      let bleed = Self.computeBleed(
        baseFont: font,
        targetLineHeight: targetLineHeight,
        textMetrics: textMetrics,
        showsCaret: caret != nil,
        endsWithCodeChip: endsWithCodeChip
      )
      let attributed = buildAttributedString(
        from: segments, baseFont: font, targetLineHeight: targetLineHeight)
      let config = HarnessSelectableTextView.ContentConfiguration(
        attributedString: attributed,
        baseFont: font,
        lineHeight: targetLineHeight,
        textMetrics: textMetrics,
        wrapMode: .wrapped,
        bleed: bleed,
        showsCaret: caret != nil,
        endsWithCodeChip: endsWithCodeChip
      )
      if let caret {
        HarnessStreamingCaretTimeline(caret: caret) { visible in
          textView(config: config, hasLinks: hasLinks, isCaretVisible: visible)
        }
      } else {
        textView(config: config, hasLinks: hasLinks, isCaretVisible: false)
      }
    }
  }

  private func textView(
    config: HarnessSelectableTextView.ContentConfiguration, hasLinks: Bool, isCaretVisible: Bool
  ) -> some View {
    HarnessBleedLayout(bleed: config.bleed) {
      HarnessSearchHighlightReader { highlight in
        HarnessInlineTextRepresentable(
          config: config,
          hasLinks: hasLinks,
          isCaretVisible: isCaretVisible,
          searchHighlight: highlight,
          linkHoverController: linkHoverController
        )
      }
    }
  }

  private static let strongWeight = fontWeight(of: Theme.Typography.harnessMdBodyStrong)
  private static let obliqueAngle: CGFloat = 0.21

  private var effectiveBaseFont: NSFont {
    guard usesMonospacedDigits else { return baseFont }
    return NSFont.monospacedDigitSystemFont(
      ofSize: baseFont.pointSize, weight: Self.fontWeight(of: baseFont))
  }

  /// フォント実測メトリクスからチップ・リンク下線・キャレットのはみ出しを厳密算出する。
  static func computeBleed(
    baseFont: NSFont,
    targetLineHeight: CGFloat,
    textMetrics: HarnessTextMetrics,
    showsCaret: Bool,
    endsWithCodeChip: Bool
  ) -> HarnessSelectableTextView.Bleed {
    let codeFont = textMetrics.nsFont(Theme.Typography.harnessMdInlineCode)
    let chipPadX = textMetrics.length(Theme.Layout.harnessMdInlineCodePadX)
    let chipPadY = textMetrics.length(Theme.Layout.harnessMdInlineCodePadY)
    let hair = textMetrics.length(Theme.Space.hair)
    let hairline = Theme.Stroke.hairline
    let underlineOffset = textMetrics.length(Theme.Layout.harnessMdLinkUnderlineOffset)
    let baseline = HarnessLineLayoutDelegate.computeBaseline(
      lineHeight: targetLineHeight, font: baseFont)

    let caretHalf = textMetrics.length(Theme.Layout.harnessStreamCaretHeight) / 2
    let caretCenterY = baseline - (baseFont.ascender + baseFont.descender) / 2
    let topExtent = max(codeFont.ascender + chipPadY - baseline, -(caretCenterY - caretHalf))
    let chipBottom = baseline - codeFont.descender + chipPadY + hair + hairline
    let linkBottom = baseline + underlineOffset + hairline
    let caretBottom = caretCenterY + caretHalf
    let maxBottom = max(chipBottom, max(linkBottom, caretBottom))

    let caretExtent = HarnessStreamingCaret.trailingExtent(textMetrics)
    let trailingExtent: CGFloat
    if showsCaret {
      trailingExtent = endsWithCodeChip ? (chipPadX + caretExtent) : max(chipPadX, caretExtent)
    } else {
      trailingExtent = max(chipPadX, caretExtent)
    }

    return HarnessSelectableTextView.Bleed(
      top: max(0, ceil(topExtent)),
      leading: ceil(chipPadX),
      bottom: max(0, ceil(maxBottom - targetLineHeight)),
      trailing: ceil(trailingExtent)
    )
  }

  private func buildAttributedString(
    from segments: [HarnessInlineSegment],
    baseFont: NSFont,
    targetLineHeight: CGFloat
  ) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = targetLineHeight
    paragraph.maximumLineHeight = targetLineHeight
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.alignment = nsTextAlignment

    let result = NSMutableAttributedString()
    for segment in segments {
      var attrs: [NSAttributedString.Key: Any] = [
        .font: resolvedNSFont(for: segment.style, baseFont: baseFont),
        .foregroundColor: resolvedColor(for: segment),
        .paragraphStyle: paragraph,
      ]
      if segment.style.contains(.strikethrough) {
        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      }
      if segment.style.contains(.emphasis), !segment.style.contains(.code) {
        attrs[.obliqueness] = Self.obliqueAngle
      }
      if segment.trailingKern > 0 {
        attrs[.kern] = segment.trailingKern
        attrs[.harnessBoundaryKern] = segment.trailingKern
      } else if tracking != 0, !segment.style.contains(.code) {
        attrs[.kern] = tracking
      }
      if let chipId = segment.chipId {
        attrs[.harnessInlineCodeChipId] = chipId
      }
      if let link = segment.link, let linkId = segment.linkId {
        attrs[.harnessLinkInstance] = HarnessInlineLinkPayload(id: linkId, url: link)
      }
      result.append(NSAttributedString(string: segment.text, attributes: attrs))
    }
    return result
  }

  private var nsTextAlignment: NSTextAlignment {
    switch alignment {
    case .leading: .left
    case .center: .center
    case .trailing: .right
    }
  }

  private func resolvedNSFont(
    for style: HarnessMarkdownInlineStyle, baseFont: NSFont
  ) -> NSFont {
    if style.contains(.code) {
      return textMetrics.nsFont(Theme.Typography.harnessMdInlineCode)
    }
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

private struct HarnessInlineTextRepresentable: NSViewRepresentable {
  let config: HarnessSelectableTextView.ContentConfiguration
  let hasLinks: Bool
  let isCaretVisible: Bool
  let searchHighlight: HarnessSearchHighlight?
  let linkHoverController: HarnessLinkHoverController?

  func makeNSView(context: Context) -> HarnessInlineLinkTextView {
    let view = HarnessInlineLinkTextView()
    view.linkHoverController = linkHoverController
    view.applyMenuContext(from: context.environment)
    view.applyContentIfNeeded(config)
    applySearch(to: view, context: context)
    view.setHasLinks(hasLinks)
    view.setCaretVisible(isCaretVisible)
    return view
  }

  func updateNSView(_ nsView: HarnessInlineLinkTextView, context: Context) {
    if nsView.linkHoverController !== linkHoverController {
      nsView.linkHoverController?.clearHover(owner: nsView)
      nsView.linkHoverController = linkHoverController
    }
    nsView.applyMenuContext(from: context.environment)
    let changed = nsView.applyContentIfNeeded(config)
    applySearch(to: nsView, context: context)
    nsView.setHasLinks(hasLinks)
    if changed {
      nsView.cancelPendingLinkInteraction()
      nsView.linkHoverController?.clearHover(owner: nsView)
    }
    nsView.setCaretVisible(isCaretVisible)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: HarnessInlineLinkTextView, context: Context
  ) -> CGSize? {
    nsView.fittingSize(for: proposal)
  }

  private func applySearch(to view: HarnessInlineLinkTextView, context: Context) {
    view.applySearchHighlight(searchHighlight)
    view.searchFragment = context.environment.harnessSearchScope?.fragment
  }

  static func dismantleNSView(_ nsView: HarnessInlineLinkTextView, coordinator: ()) {
    nsView.cancelPendingLinkInteraction()
    nsView.linkHoverController?.clearHover(owner: nsView, detaching: true)
    nsView.linkHoverController = nil
  }
}
