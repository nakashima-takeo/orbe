import SwiftUI

struct HarnessTabStateView: View {
  let kind: HarnessStatePanelKind
  let actions: HarnessStreamActions

  @Environment(\.localization) private var localization

  var body: some View {
    TabStatePanel(title: titleText, detail: detailText, action: action) { panelIcon }
  }

  private var action: TabStateAction? {
    guard case .fatal = kind else { return nil }
    return TabStateAction(
      title: localization.string(.harnessActionReconnect), perform: actions.onRetryConnect)
  }

  @ViewBuilder
  private var panelIcon: some View {
    switch kind {
    case .dormant:
      StatusGlyphView(kind: .dormant, size: Theme.Space.bar)
    case .fatal, .unavailable:
      MarkGlyph(kind: .errorCircle, width: Theme.Space.bar, color: Color.theme.danger)
    }
  }

  private var titleText: String {
    switch kind {
    case .dormant:
      localization.string(.harnessStateDormantTitle)
    case .fatal:
      localization.string(.harnessStateFatalTitle)
    case .unavailable(.databaseUnavailable):
      localization.string(.harnessStateDbUnavailableTitle)
    case .unavailable(.corruptConversation):
      localization.string(.harnessStateCorruptTitle)
    case .unavailable(.loadFailed):
      localization.string(.harnessStateLoadFailedTitle)
    }
  }

  private var detailText: String {
    switch kind {
    case .dormant:
      localization.string(.harnessStateDormantDetail)
    case .fatal(let reason):
      reason
    case .unavailable(.databaseUnavailable(let reason)):
      combineDetail(localization.string(.harnessStateDbUnavailableDetail), reason: reason)
    case .unavailable(.corruptConversation):
      localization.string(.harnessStateCorruptDetail)
    case .unavailable(.loadFailed(let reason)):
      combineDetail(localization.string(.harnessStateLoadFailedDetail), reason: reason)
    }
  }

  private func combineDetail(_ guidance: String, reason: String) -> String {
    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? guidance : "\(guidance)\n\(trimmed)"
  }
}

struct HarnessStreamBannerView: View {
  let banner: HarnessStreamBanner
  let actions: HarnessStreamActions
  var canRetryFreshSubmit: () -> Bool = { true }
  var onRetryFreshSubmit: () -> Void = {}
  var onDismiss: (HarnessStreamBanner.DismissAction) -> Void = { _ in }
  var onInterrupt: () -> Void = {}
  var onInspectSession: (String) -> Void = { _ in }

  @Environment(\.localization) private var localization

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      bannerGlyph
      messageText
        .frame(maxWidth: .infinity, alignment: .leading)
      ForEach(Array(banner.secondaryActions.enumerated()), id: \.offset) { _, secondary in
        actionButton(secondary, isPrimary: false)
      }
      if let primary = banner.primaryAction {
        actionButton(primary, isPrimary: true)
      }
      if let dismiss = banner.dismissAction {
        HarnessBannerDismissButton(action: dismiss, onDismiss: onDismiss)
      }
    }
    .padding(.horizontal, Theme.Layout.harnessStreamPadX)
    .padding(.vertical, Theme.Layout.harnessBannerPadY)
    .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth)
    .frame(maxWidth: .infinity)
    .background(backgroundColor)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(Color.theme.harnessBannerBorder)
        .frame(height: Theme.Stroke.hairline)
    }
  }

  private var messageText: some View {
    HarnessDisplayTextView(text: banner.message)
      .font(Font.theme.harnessLogBodyProse)
      .foregroundStyle(Color.theme.textPrimary)
      .lineLimit(2)
      .textSelection(.enabled)
  }

  @ViewBuilder
  private var bannerGlyph: some View {
    if banner.isConnecting {
      StatusGlyphView(kind: .working, size: Theme.Space.beat)
    } else {
      switch banner.tone {
      case .neutral:
        StatusGlyphView(kind: .idle, size: Theme.Space.beat)
      case .warning:
        MarkGlyph(kind: .warning, width: Theme.Space.beat, color: Color.theme.conflict)
      case .danger:
        MarkGlyph(kind: .errorCircle, width: Theme.Space.beat, color: Color.theme.danger)
      }
    }
  }

  private var backgroundColor: Color {
    switch banner.tone {
    case .neutral: Color.theme.harnessBannerNeutralBg
    case .warning: Color.theme.harnessBannerWarningBg
    case .danger: Color.theme.harnessBannerDangerBg
    }
  }

  @ViewBuilder
  private func actionButton(_ action: HarnessStreamBanner.Action, isPrimary: Bool) -> some View {
    switch action {
    case .configureAdapter(let kind):
      StatusActionButton(
        title: localization.string(.harnessActionConfigureAdapter), isPrimary: isPrimary,
        action: { actions.onOpenAdapterSettings(kind) })
    case .retryConnect:
      StatusActionButton(
        title: localization.string(.harnessActionRetry), isPrimary: isPrimary,
        action: actions.onRetryConnect)
    case .reconnect:
      StatusActionButton(
        title: localization.string(.harnessActionReconnect), isPrimary: isPrimary,
        action: actions.onRetryConnect)
    case .retryFreshSubmit:
      HarnessBannerFreshRetryButton(
        canRetry: canRetryFreshSubmit, isPrimary: isPrimary, onRetry: onRetryFreshSubmit)
    case .openModelPalette:
      StatusActionButton(
        title: localization.string(.harnessActionSwitchModel), isPrimary: isPrimary,
        action: actions.onOpenModelPalette)
    case .selectModel:
      StatusActionButton(
        title: localization.string(.harnessActionSelectModel), isPrimary: isPrimary,
        action: actions.onOpenModelPalette)
    case .openUsagePopover:
      StatusActionButton(
        title: localization.string(.harnessActionOpenUsage), isPrimary: isPrimary,
        action: actions.onOpenUsagePopover)
    case .interruptConversation:
      StatusActionButton(
        title: localization.string(.harnessActionStopConversation), isPrimary: isPrimary,
        isDestructive: true, action: onInterrupt)
    case .inspectSession(let sessionId, let label):
      StatusActionButton(
        title: localization.format(.harnessActionOpenNamedSession, label), isPrimary: isPrimary,
        action: { onInspectSession(sessionId) })
    }
  }
}

private struct HarnessBannerFreshRetryButton: View {
  let canRetry: () -> Bool
  let isPrimary: Bool
  let onRetry: () -> Void

  @Environment(\.localization) private var localization

  var body: some View {
    let isEnabled = canRetry()
    StatusActionButton(
      title: localization.string(.harnessActionRetry), isPrimary: isPrimary, action: onRetry
    )
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : Theme.Opacity.disabled)
  }
}

private struct HarnessBannerDismissButton: View {
  let action: HarnessStreamBanner.DismissAction
  let onDismiss: (HarnessStreamBanner.DismissAction) -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    Button {
      onDismiss(action)
    } label: {
      MarkGlyph(
        kind: .failure, width: Theme.Layout.harnessBannerDismissGlyph,
        color: isHovered ? Color.theme.textPrimary : Color.theme.textMuted
      )
      .frame(width: Theme.Layout.harnessButtonHeight, height: Theme.Layout.harnessButtonHeight)
      .background(
        RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius)
          .fill(isHovered ? Color.theme.hoverFill : Color.clear)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(localization.string(helpKey))
    .accessibilityLabel(localization.string(helpKey))
  }

  private var helpKey: L10nKey {
    switch action {
    case .dismissTransientError: .harnessTransientErrorDismiss
    case .returnToDraft: .harnessActionReturnToDraftHelp
    case .dismissExhaustedStopBanner: .harnessBannerExhaustedStopDismissHelp
    }
  }
}
