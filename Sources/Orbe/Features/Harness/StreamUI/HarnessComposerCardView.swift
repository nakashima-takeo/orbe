import SwiftUI

struct HarnessComposerCardView: View {
  let composer: HarnessComposerModel
  let inquiryDock: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextZoom) private var textZoom

  private var inputMetrics: MessageTextView.Metrics {
    let textMetrics = textZoom?.metrics ?? .standard
    let lineHeight = textMetrics.rowHeight(Theme.Layout.harnessComposerInputLineHeight)
    return MessageTextView.Metrics(
      font: textMetrics.nsFont(Theme.Typography.harnessComposerInput),
      height: lineHeight,
      lineHeight: lineHeight,
      leading: 0,
      trailing: 0
    )
  }

  var body: some View {
    let hasFooter = stream.usageStore != nil
    let isDraft = stream.isDraft
    VStack(spacing: Theme.Layout.harnessUsageFooterTopGap) {
      card
        .harnessPopoverCardAnchor(
          placement: stream.popoverPlacement, in: stream.popoverAnchorHost)
      if hasFooter {
        HarnessUsageFooterStrip(
          target: stream.usageTarget, isOpen: stream.activePopoverKind == .usage,
          onTap: { stream.openUsagePopover() }
        )
        .harnessPopoverAnchor(.usageFooter, in: stream.popoverAnchorHost)
        .padding(.horizontal, Theme.Layout.harnessUsageFooterInset)
      }
    }
    .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth)
    .padding(.horizontal, Theme.Layout.harnessStreamPadX)
    .padding(.top, isDraft ? 0 : Theme.Layout.harnessComposerOuterPadTop)
    .padding(.bottom, isDraft ? 0 : outerPadBottom(hasFooter: hasFooter))
    .frame(maxWidth: .infinity)
  }

  private var card: some View {
    let isFocused = stream.focusCoordinator.activeFocus == .composer
    return VStack(alignment: .leading, spacing: 0) {
      topSection
      if stream.showsQueuedInputs {
        HarnessComposerQueuedRow(
          inputs: stream.queuedHumanInputs,
          isTopEdge: !stream.hasActiveInquiry && !stream.showsComposerLiveStatus,
          isBottomEdge: !stream.showsComposerInput
        )
      }
      Group {
        if stream.showsComposerInput {
          inputSection(isMinimalDuringInquiry: stream.hasActiveInquiry)
        }
        if !stream.hasActiveInquiry {
          HarnessComposerToolbar(composer: composer, stream: stream)
        }
      }
      .opacity(stream.asksTrust ? Theme.Opacity.harnessComposerAwaitingTrust : 1)
      .allowsHitTesting(!stream.asksTrust)
    }
    .padding(Theme.Stroke.hairline)
    .background { shellBackground }
    .overlay { shellBorder(isFocused: isFocused).allowsHitTesting(false) }
    .transformAnchorPreference(
      key: HarnessComposerInputAnchorKey.self, value: .bounds, transform: recordDraftSlashAnchor)
  }

  private func recordDraftSlashAnchor(_ value: inout Anchor<CGRect>?, _ bounds: Anchor<CGRect>) {
    if stream.isDraft, showsSlashPopup { value = bounds }
  }

  private func outerPadBottom(hasFooter: Bool) -> CGFloat {
    hasFooter
      ? Theme.Layout.harnessComposerOuterPadBottomWithFooter
      : Theme.Layout.harnessComposerOuterPadBottom
  }

  @ViewBuilder
  private var topSection: some View {
    if let request = stream.trustPrompt.request {
      HarnessTrustPromptView(request: request, model: stream.trustPrompt, stream: stream)
      dockDivider
    } else if stream.hasActiveInquiry {
      HarnessInquiryDockView(model: inquiryDock, stream: stream)
      if stream.showsComposerInput || stream.showsQueuedInputs { dockDivider }
    } else if let selection = stream.rewindSelection {
      HarnessComposerRewindStrip(selection: selection, stream: stream)
    } else if stream.showsComposerLiveStatus {
      HarnessComposerLiveStatusView(stream: stream)
    }
  }

  private var dockDivider: some View {
    Rectangle()
      .fill(Color.theme.surface1)
      .frame(height: Theme.Stroke.hairline)
  }

  private func inputSection(isMinimalDuringInquiry: Bool) -> some View {
    HarnessComposerTextField(
      text: composer.draft,
      programmaticSerial: composer.programmaticTextSerial,
      discardUndo: composer.programmaticDiscardUndo,
      placeholder: placeholder,
      isEditable: stream.canCompose,
      maxLines: 6,
      metrics: inputMetrics,
      focusCoordinator: stream.focusCoordinator,
      focusSlot: .composer,
      onWindowAttached: { _ in stream.handleComposerTextViewAttached() },
      onUserTextChange: { composer.updateDraftFromUser($0) },
      onCompositionChange: { composer.setComposing($0) },
      onCommit: { stream.handleComposerCommit() },
      onKeyCommand: { command in stream.handleComposerMoveCommand(command) }
    )
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, Theme.Layout.harnessComposerInputPadTop)
    .padding(.horizontal, Theme.Layout.harnessComposerInputPadX)
    .padding(
      .bottom,
      isMinimalDuringInquiry
        ? Theme.Layout.harnessComposerInputPadTop
        : Theme.Layout.harnessComposerInputPadBottom
    )
    .anchorPreference(key: HarnessComposerInputAnchorKey.self, value: .bounds) { bounds in
      !stream.isDraft && showsSlashPopup ? bounds : nil
    }
  }

  private var placeholder: String {
    stream.home?.exitOrigin == nil ? localization.string(placeholderKey) : ""
  }

  private var placeholderKey: L10nKey {
    if stream.isFreshConnecting || stream.rewindSubmission != nil {
      return .harnessComposerPlaceholderConnecting
    }
    if stream.isDraft || stream.isFreshFailure { return .harnessComposerPlaceholderDraft }
    if !stream.isLive { return .harnessComposerPlaceholderOffline }
    if stream.inspectedSessionId != nil { return .harnessComposerPlaceholderSubagent }
    if stream.queuesHumanInput { return .harnessComposerPlaceholderQueued }
    return .harnessComposerPlaceholderLive
  }

  private var showsSlashPopup: Bool {
    stream.canCompose && composer.hasSlashCandidates
      && stream.focusCoordinator.activeFocus == .composer
  }

  private var shellBackground: some View {
    RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerCardRadius)
      .fill(
        Color.theme.harnessComposerBg.shadow(
          .inner(color: Color.theme.harnessComposerInnerShimmer, radius: 0, x: 0, y: 1))
      )
      .shadow(
        color: Color.theme.harnessComposerShadow,
        radius: Theme.Layout.harnessComposerShadowRadius,
        x: 0,
        y: Theme.Layout.harnessComposerShadowY
      )
  }

  @ViewBuilder
  private func shellBorder(isFocused: Bool) -> some View {
    let radius = Theme.Layout.harnessComposerCardRadius
    ZStack {
      if isFocused {
        let halo = Theme.Layout.harnessComposerFocusHaloWidth
        RoundedRectangle(cornerRadius: radius + halo)
          .strokeBorder(Color.theme.harnessComposerFocusHalo, lineWidth: halo)
          .padding(-halo)
      }
      RoundedRectangle(cornerRadius: radius)
        .strokeBorder(
          isFocused ? Color.theme.harnessComposerBorderFocus : Color.theme.harnessComposerBorder,
          lineWidth: Theme.Stroke.hairline
        )
    }
  }
}

private struct HarnessComposerQueuedRow: View {
  let inputs: [String]
  let isTopEdge: Bool
  let isBottomEdge: Bool

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      Text(localization.format(.harnessComposerQueuedHeader, inputs.count))
        .font(Font.theme.harnessLogAction)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize()
      if let first = inputs.first {
        fontResolver.text(
          HarnessTextSanitizer.sanitizeTitle(first, limit: HarnessTextSanitizer.defaultTitleLimit),
          base: Theme.Typography.harnessToolbar
        )
        .font(Font.theme.harnessToolbar)
        .foregroundStyle(Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
      }
      Spacer(minLength: 0)
      if inputs.count > 1 {
        Text(localization.format(.harnessComposerQueuedMore, inputs.count - 1))
          .font(Font.theme.harnessLogAction)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .fixedSize()
      }
    }
    .padding(.horizontal, Theme.Layout.harnessComposerQueuedPadX)
    .padding(.vertical, Theme.Layout.harnessComposerQueuedPadY)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.theme.bgSunken)
    .overlay(alignment: .bottom) {
      if !isBottomEdge {
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
      }
    }
    .clipShape(HarnessComposerCardTopShape(isRounded: isTopEdge, isBottomRounded: isBottomEdge))
  }
}

struct HarnessComposerCardTopShape: Shape {
  var isRounded = true
  var isBottomRounded = false

  func path(in rect: CGRect) -> Path {
    let topRadius =
      isRounded ? Theme.Layout.harnessComposerCardRadius - Theme.Stroke.hairline : 0
    let bottomRadius =
      isBottomRounded ? Theme.Layout.harnessComposerCardRadius - Theme.Stroke.hairline : 0
    return UnevenRoundedRectangle(
      topLeadingRadius: topRadius,
      bottomLeadingRadius: bottomRadius,
      bottomTrailingRadius: bottomRadius,
      topTrailingRadius: topRadius
    )
    .path(in: rect)
  }
}
