import AppKit
import SwiftUI

struct HarnessMarkdownInlineTextView: View {
  let runs: [HarnessMarkdownInlineRun]
  let baseFont: NSFont
  let lineHeight: CGFloat
  var tracking: CGFloat = 0
  var baseColor: NSColor = Theme.Color.textPrimary
  var alignment: TextAlignment = .leading
  var usesMonospacedDigits = false
  var caret: HarnessStreamingCaret?

  @Environment(\.harnessLinkHover) private var linkHoverController
  @Environment(\.harnessTextMetrics) private var textMetrics
  @Environment(\.harnessFileLinks) private var fileLinks
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let runs = caret == nil ? runs : Self.withoutGrowingPath(runs)
    HarnessFileReferenceReader(paths: Self.localPaths(in: runs), links: fileLinks) { resolved in
      content(runs: runs, resolvedPaths: resolved)
    }
  }

  private static func localPaths(in runs: [HarnessMarkdownInlineRun]) -> [String] {
    runs.compactMap { run in
      if case .localPath(let reference)? = run.link?.link { reference.path } else { nil }
    }
  }

  private static func withoutGrowingPath(
    _ runs: [HarnessMarkdownInlineRun]
  ) -> [HarnessMarkdownInlineRun] {
    var result = runs
    var following = ""
    var growingLinkId: Int?
    for (index, run) in runs.enumerated().reversed() {
      let runLinkId = run.link?.id
      guard
        HarnessMarkdownLink.mayGrow(before: following)
          || (growingLinkId != nil && runLinkId == growingLinkId)
      else { break }
      if case .localPath? = run.link?.link {
        growingLinkId = runLinkId
        result[index] = HarnessMarkdownInlineRun(run.text, style: run.style)
      }
      following = run.text + following
    }
    return result
  }

  @ViewBuilder
  private func content(
    runs: [HarnessMarkdownInlineRun], resolvedPaths: [String: String]
  ) -> some View {
    let font = effectiveBaseFont
    let targetLineHeight = font.pointSize * lineHeight
    let segments = HarnessInlineCodeSpacing.buildSegments(
      from: runs, baseFont: font, textMetrics: textMetrics, resolvedPaths: resolvedPaths)
    if segments.isEmpty {
      if let caret {
        HarnessStreamingCaretBar(caret: caret)
          .frame(height: targetLineHeight, alignment: .center)
      }
    } else {
      let endsWithCodeChip = segments.last?.chipId != nil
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
      let schedule = CaretSchedule(caret: caret, reduceMotion: reduceMotion)
      VisibleTimelineView(schedule, monitorsVisibility: schedule.blinks) { date in
        textView(config: config, isCaretVisible: schedule.isVisible(at: date))
      }
    }
  }

  struct CaretSchedule: TimelineSchedule {
    let caret: HarnessStreamingCaret?
    let reduceMotion: Bool

    var blinks: Bool { caret?.isStatic == false && !reduceMotion }

    func isVisible(at date: Date) -> Bool {
      caret != nil && (!blinks || HarnessStreamingCaretClock.isVisible(at: date))
    }

    func entries(from startDate: Date, mode: Mode) -> AnySequence<Date> {
      guard blinks else { return AnySequence(CollectionOfOne(startDate)) }
      let schedule = PeriodicTimelineSchedule(
        from: HarnessStreamingCaretClock.epoch, by: HarnessStreamingCaretClock.halfPeriod)
      return AnySequence(schedule.entries(from: startDate, mode: mode))
    }
  }

  private func textView(
    config: HarnessSelectableTextView.ContentConfiguration, isCaretVisible: Bool
  ) -> some View {
    HarnessBleedLayout(bleed: config.bleed) {
      HarnessSearchHighlightReader { highlight in
        HarnessInlineTextRepresentable(
          config: config,
          isCaretVisible: isCaretVisible,
          searchHighlight: highlight,
          linkHoverController: linkHoverController,
          fileLinks: fileLinks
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
        attrs[.harnessLinkInstance] = HarnessInlineLinkPayload(id: linkId, target: link)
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
    for style: MarkdownInlineStyle, baseFont: NSFont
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
  let isCaretVisible: Bool
  let searchHighlight: HarnessSearchHighlight?
  let linkHoverController: HarnessLinkHoverController?
  let fileLinks: HarnessFileLinkContext?

  func makeNSView(context: Context) -> HarnessInlineLinkTextView {
    let view = HarnessInlineLinkTextView()
    view.linkHoverController = linkHoverController
    view.applyMenuContext(from: context.environment)
    view.fileLinks = fileLinks
    view.applyContentIfNeeded(config)
    view.applyStreamContext(from: context.environment, searchHighlight: searchHighlight)
    view.setCaretVisible(isCaretVisible)
    return view
  }

  func updateNSView(_ nsView: HarnessInlineLinkTextView, context: Context) {
    if nsView.linkHoverController !== linkHoverController {
      nsView.cancelPendingLinkInteraction()
      nsView.linkHoverController?.clearHover(owner: nsView)
      nsView.linkHoverController = linkHoverController
    }
    nsView.applyMenuContext(from: context.environment)
    nsView.fileLinks = fileLinks
    nsView.applyContentIfNeeded(config)
    nsView.applyStreamContext(from: context.environment, searchHighlight: searchHighlight)
    nsView.setCaretVisible(isCaretVisible)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: HarnessInlineLinkTextView, context: Context
  ) -> CGSize? {
    nsView.fittingSize(for: proposal)
  }

  static func dismantleNSView(_ nsView: HarnessInlineLinkTextView, coordinator: ()) {
    nsView.cancelPendingLinkInteraction()
    nsView.linkHoverController?.clearHover(owner: nsView, detaching: true)
    nsView.linkHoverController = nil
  }
}
