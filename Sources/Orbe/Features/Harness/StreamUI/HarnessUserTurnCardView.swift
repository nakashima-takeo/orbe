import AppKit
import SwiftUI

extension HarnessTextMetrics {
  var userTurnTypography: (font: NSFont, lineHeight: CGFloat) {
    let font = nsFont(Theme.Typography.harnessUserBody)
    return (font, font.pointSize * Theme.Typography.harnessUserBodyLineHeight)
  }
}

struct HarnessUserTurnCardView: View {
  let itemId: String
  let skill: String?
  let text: String
  let spine: HarnessTurnSpineModel
  let isStaticPreview: Bool

  @Environment(\.harnessTextMetrics) private var textMetrics
  @Environment(\.homeExitMotion) private var homeExitMotion

  nonisolated static func textInset(_ textMetrics: HarnessTextMetrics) -> CGFloat {
    let font = textMetrics.nsFont(Theme.Typography.harnessUserPrompt)
    let prompt = NSAttributedString(string: promptMark, attributes: [.font: font])
    return Theme.Layout.harnessUserCardPadX + prompt.size().width
      + Theme.Layout.harnessUserCardGap
  }

  private nonisolated static let promptMark = "❯"

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessUserCardRadius)
    let surfaceOpacity = homeExitMotion.userTurnSurfaceOpacity
    return HStack(alignment: .firstTextBaseline, spacing: Theme.Layout.harnessUserCardGap) {
      Text(verbatim: Self.promptMark)
        .font(textMetrics.font(Theme.Typography.harnessUserPrompt))
        .foregroundStyle(Color.theme.accentBright)
        .fixedSize()
        .opacity(surfaceOpacity)
      HarnessUserTurnText(
        skill: skill, text: text, textMetrics: textMetrics, motion: homeExitMotion
      )
      .harnessSearchPart(.text)
    }
    .padding(.horizontal, Theme.Layout.harnessUserCardPadX)
    .padding(.vertical, Theme.Layout.harnessUserCardPadY)
    .background {
      shape
        .fill(Color.theme.harnessUserSurface)
        .overlay(alignment: .top) {
          Rectangle()
            .fill(Color.theme.harnessUserSurfaceHighlight)
            .frame(height: Theme.Stroke.hairline)
            .padding(.horizontal, Theme.Layout.harnessUserCardRadius)
        }
        .opacity(surfaceOpacity)
    }
    .overlay {
      shape.strokeBorder(Color.theme.harnessUserSurfaceBorder, lineWidth: Theme.Stroke.hairline)
        .opacity(surfaceOpacity)
    }
    .overlay {
      HarnessUserTurnLandingOverlay(
        itemId: itemId, spine: spine, isStaticPreview: isStaticPreview, shape: shape)
    }
  }
}

private struct HarnessUserTurnText: View {
  let skill: String?
  let text: String
  let textMetrics: HarnessTextMetrics
  let motion: HomeExitMotion

  var body: some View {
    let (font, lineHeight) = textMetrics.userTurnTypography
    let baseline = HarnessLineLayoutDelegate.computeBaseline(lineHeight: lineHeight, font: font)
    HarnessSearchHighlightReader { highlight in
      HarnessUserTurnTextRepresentable(
        key: .init(skill: skill, text: text, textMetrics: textMetrics),
        searchHighlight: highlight,
        homeExitText: HomeExitTextState(motion: motion, textMetrics: textMetrics, skill: skill))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .alignmentGuide(.firstTextBaseline) { $0.height > 0 ? baseline : 0 }
  }
}

private struct HarnessUserTurnTextRepresentable: NSViewRepresentable {
  struct ContentKey: Equatable {
    let skill: String?
    let text: String
    let textMetrics: HarnessTextMetrics
  }

  final class Coordinator {
    var appliedKey: ContentKey?
  }

  let key: ContentKey
  let searchHighlight: HarnessSearchHighlight?
  let homeExitText: HomeExitTextState?

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> HarnessUserTurnTextView {
    let view = HarnessUserTurnTextView()
    updateNSView(view, context: context)
    return view
  }

  func updateNSView(_ view: HarnessUserTurnTextView, context: Context) {
    view.applyMenuContext(from: context.environment)
    if context.coordinator.appliedKey != key {
      if view.selectedRange().length > 0 {
        view.setSelectedRange(NSRange(location: 0, length: 0))
      }
      view.applyContentIfNeeded(configuration())
      context.coordinator.appliedKey = key
    }
    view.applyStreamContext(from: context.environment, searchHighlight: searchHighlight)
    view.setHomeExitText(homeExitText)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: HarnessUserTurnTextView, context: Context
  ) -> CGSize? {
    guard nsView.textStorage?.length != 0 else { return .zero }
    return nsView.fittingSize(for: proposal)
  }

  private func configuration() -> HarnessSelectableTextView.ContentConfiguration {
    let (font, lineHeight) = key.textMetrics.userTurnTypography
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    paragraph.lineBreakMode = .byWordWrapping
    let string = HarnessStreamItem.userTurnText(skill: key.skill, text: key.text)
    let attributed = NSMutableAttributedString(
      string: string,
      attributes: [
        .font: font, .foregroundColor: Theme.Color.harnessUserTextStrong,
        .paragraphStyle: paragraph,
      ])
    if let skill = key.skill {
      let length = skill.utf16.count + (key.text.isEmpty ? 0 : 1)
      attributed.addAttributes(
        [
          .font: key.textMetrics.nsFont(Theme.Typography.harnessUserSkill),
          .foregroundColor: Theme.Color.accentBright,
        ], range: NSRange(location: 0, length: length))
    }
    return .init(
      attributedString: attributed, baseFont: font, lineHeight: lineHeight,
      textMetrics: key.textMetrics, wrapMode: .wrapped, bleed: .zero, showsCaret: false,
      endsWithCodeChip: false)
  }
}

final class HarnessUserTurnTextView: HarnessSelectableTextView {
  private var homeExitText: HomeExitTextState?

  func setHomeExitText(_ next: HomeExitTextState?) {
    guard next != homeExitText else { return }
    homeExitText = next
    needsDisplay = true
  }

  override func isPointInInteractiveArea(_ localPoint: NSPoint) -> Bool {
    homeExitText == nil && super.isPointInInteractiveArea(localPoint)
  }

  private var anchorOffset: CGFloat {
    guard let clip = enclosingScrollView?.contentView else { return 0 }
    let top = clip.isFlipped ? clip.bounds.minY : clip.bounds.maxY
    let viewportTop = convert(NSPoint(x: 0, y: top), from: clip).y
    return HomeExitPart.userTextTop + viewportTop
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let homeExitText, let container = textContainer else {
      super.draw(dirtyRect)
      return
    }
    homeExitText.draw(
      layoutManager: harnessLayoutManager, in: container, origin: textContainerOrigin,
      dirtyRect: dirtyRect.intersection(bounds).intersection(visibleRect),
      anchorOffset: anchorOffset)
  }
}

private struct HarnessUserTurnLandingOverlay: View {
  let itemId: String
  let spine: HarnessTurnSpineModel
  let isStaticPreview: Bool
  let shape: RoundedRectangle

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var highlightOpacity: Double = 0

  var body: some View {
    let active = spine.landingHighlight.flatMap { $0.anchorId == itemId ? $0 : nil }
    let opacity = reduceMotion || isStaticPreview ? (active == nil ? 0 : 1) : highlightOpacity
    shape
      .fill(Color.theme.harnessTurnLandingFill)
      .overlay {
        shape.strokeBorder(
          Color.theme.harnessTurnLandingBorder,
          lineWidth: Theme.Layout.harnessTurnLandingBorderWidth)
      }
      .opacity(opacity)
      .allowsHitTesting(false)
      .onAppear { syncHighlight(active) }
      .onChange(of: active) { _, next in syncHighlight(next) }
  }

  private func syncHighlight(_ active: HarnessTurnLandingHighlight?) {
    guard !reduceMotion, !isStaticPreview else { return }
    var instant = Transaction()
    instant.disablesAnimations = true
    switch active?.phase {
    case nil:
      withTransaction(instant) { highlightOpacity = 0 }
    case .lit:
      withTransaction(instant) { highlightOpacity = 1 }
    case .fading(let startedAt, let duration):
      let remaining = max(0, duration - Date().timeIntervalSince(startedAt))
      let start = duration > 0 ? remaining / duration : 0
      guard abs(highlightOpacity - start) > 0.05 else {
        withAnimation(.easeOut(duration: remaining)) { highlightOpacity = 0 }
        return
      }
      withTransaction(instant) { highlightOpacity = start }
      Task { @MainActor in
        withAnimation(.easeOut(duration: remaining)) { highlightOpacity = 0 }
      }
    }
  }
}
