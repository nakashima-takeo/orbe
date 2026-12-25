import SwiftUI

struct HarnessUserTurnCardView: View {
  let itemId: String
  let skill: String?
  let text: String
  let isFirst: Bool
  let spine: HarnessTurnSpineModel
  let isStaticPreview: Bool

  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.harnessTextMetrics) private var textMetrics
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.homeExitMotion) private var homeExitMotion
  @State private var highlightOpacity: Double = 0

  nonisolated static func textInset(_ textMetrics: HarnessTextMetrics) -> CGFloat {
    let font = textMetrics.nsFont(Theme.Typography.harnessUserPrompt)
    let prompt = NSAttributedString(string: promptMark, attributes: [.font: font])
    return Theme.Layout.harnessUserCardPadX + prompt.size().width
      + Theme.Layout.harnessUserCardGap
  }

  private nonisolated static let promptMark = "❯"

  private var activeHighlight: HarnessTurnLandingHighlight? {
    spine.landingHighlight?.anchorId == itemId ? spine.landingHighlight : nil
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessUserCardRadius)
    let active = activeHighlight
    let surfaceOpacity = homeExitMotion.userTurnSurfaceOpacity
    return HStack(alignment: .firstTextBaseline, spacing: Theme.Layout.harnessUserCardGap) {
      Text(verbatim: Self.promptMark)
        .font(textMetrics.font(Theme.Typography.harnessUserPrompt))
        .foregroundStyle(Color.theme.accentBright)
        .fixedSize()
        .opacity(surfaceOpacity)
      userTurnText
        .homeExitText(homeExitMotion, textMetrics: textMetrics)
        .harnessSearchPart(.text)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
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
    .overlay { landingHighlightView(shape, active: active) }
    .onAppear { syncHighlight(active) }
    .onChange(of: active) { _, next in syncHighlight(next) }
    .padding(.top, isFirst ? 0 : Theme.Layout.harnessTurnTopGap)
    .padding(.bottom, Theme.Layout.harnessTurnBottomGap)
  }

  @ViewBuilder
  private var userTurnText: some View {
    let string = HarnessStreamItem.userTurnText(skill: skill, text: text)
    let bodyFont = textMetrics.nsFont(Theme.Typography.harnessUserBody)
    if skill != nil, text.isEmpty {
      HarnessSearchableText(string: string)
        .font(textMetrics.font(Theme.Typography.harnessUserSkill))
        .foregroundStyle(Color.theme.accentBright)
    } else {
      HarnessSearchableText(
        string: string, plain: plainText(skill: skill, bodyFont: bodyFont),
        styled: { attributedText(skill: skill, bodyFont: bodyFont) }
      )
      .font(Font(bodyFont as CTFont))
      .lineSpacing(
        bodyFont.extraLeading(lineHeight: Theme.Typography.harnessUserBodyLineHeight)
      )
      .foregroundStyle(Color.theme.harnessUserTextStrong)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func plainText(skill: String?, bodyFont: NSFont) -> Text {
    let body = fontResolver.text(text, base: bodyFont)
    guard let skill else { return body }
    return Text(verbatim: "\(skill) ")
      .font(textMetrics.font(Theme.Typography.harnessUserSkill))
      .foregroundStyle(Color.theme.accentBright) + body
  }

  private func attributedText(skill: String?, bodyFont: NSFont) -> AttributedString {
    let body = fontResolver.attributed(text, base: bodyFont)
    guard let skill else { return body }
    var lead = AttributedString("\(skill) ")
    lead.font = textMetrics.font(Theme.Typography.harnessUserSkill)
    lead.foregroundColor = Color.theme.accentBright
    return lead + body
  }

  private func landingHighlightView(
    _ shape: RoundedRectangle, active: HarnessTurnLandingHighlight?
  ) -> some View {
    let opacity = reduceMotion || isStaticPreview ? (active == nil ? 0 : 1) : highlightOpacity
    return
      shape
      .fill(Color.theme.harnessTurnLandingFill)
      .overlay {
        shape.strokeBorder(
          Color.theme.harnessTurnLandingBorder,
          lineWidth: Theme.Layout.harnessTurnLandingBorderWidth)
      }
      .opacity(opacity)
      .allowsHitTesting(false)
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
