import SwiftUI

/// 中央状態パネル（休眠・履歴なしの致命終了・利用不可）。
struct HarnessTabStateView: View {
  let kind: HarnessStatePanelKind
  let actions: HarnessStreamActions

  @Environment(\.localization) private var localization

  var body: some View {
    VStack(spacing: Theme.Space.beat) {
      panelIcon
      Text(titleText)
        .font(Font.theme.harnessStateTitle)
        .foregroundStyle(Color.theme.textPrimary)
      if !detailText.isEmpty {
        Text(verbatim: detailText)
          .font(Font.theme.harnessStateBody)
          .lineSpacing(
            Theme.Typography.harnessStateBody.extraLeading(lineHeight: Theme.Typography.lineBody)
          )
          .foregroundStyle(Color.theme.textSecondary)
          .multilineTextAlignment(.center)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      if case .fatal = kind {
        HarnessActionButton(
          title: localization.string(.harnessActionReconnect), isPrimary: true,
          action: actions.onRetryConnect)
      }
    }
    .padding(Theme.Space.phrase)
    .frame(maxWidth: Theme.Layout.harnessStatePanelMaxWidth)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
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

/// ストリーム・ドラフト上端のバナー（過去ログ閲覧中・再開中・致命終了後・初回接続の失敗・全候補不可・回復待ち・
/// 全候補枯渇の停止・一時エラー）。
/// 主・副のボタンと、右端の閉じるボタンを持つ。入力欄の内容は再試行ボタンの末端だけが読む。
struct HarnessStreamBannerView: View {
  let banner: HarnessStreamBanner
  let actions: HarnessStreamActions
  var composer: HarnessComposerModel?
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
      HarnessActionButton(
        title: localization.string(.harnessActionConfigureAdapter), isPrimary: isPrimary,
        action: { actions.onOpenAdapterSettings(kind) })
    case .retryConnect:
      HarnessActionButton(
        title: localization.string(.harnessActionRetry), isPrimary: isPrimary,
        action: actions.onRetryConnect)
    case .reconnect:
      HarnessActionButton(
        title: localization.string(.harnessActionReconnect), isPrimary: isPrimary,
        action: actions.onRetryConnect)
    case .retryFreshSubmit:
      HarnessBannerFreshRetryButton(
        composer: composer, isPrimary: isPrimary, onRetry: onRetryFreshSubmit)
    case .openModelPalette:
      HarnessActionButton(
        title: localization.string(.harnessActionSwitchModel), isPrimary: isPrimary,
        action: actions.onOpenModelPalette)
    case .selectModel:
      HarnessActionButton(
        title: localization.string(.harnessActionSelectModel), isPrimary: isPrimary,
        action: actions.onOpenModelPalette)
    case .openUsagePopover:
      HarnessActionButton(
        title: localization.string(.harnessActionOpenUsage), isPrimary: isPrimary,
        action: actions.onOpenUsagePopover)
    case .interruptConversation:
      HarnessActionButton(
        title: localization.string(.harnessActionStopConversation), isPrimary: isPrimary,
        isDestructive: true, action: onInterrupt)
    case .inspectSession(let sessionId, let label):
      HarnessActionButton(
        title: localization.format(.harnessActionOpenNamedSession, label), isPrimary: isPrimary,
        action: { onInspectSession(sessionId) })
    }
  }
}

/// 初回失敗の再試行ボタン。入力欄に送れる文字があるときだけ押せる（入力欄の購読をこの末端に閉じる）。
private struct HarnessBannerFreshRetryButton: View {
  let composer: HarnessComposerModel?
  let isPrimary: Bool
  let onRetry: () -> Void

  @Environment(\.localization) private var localization

  var body: some View {
    let isEnabled = composer?.hasSubmittableText ?? true
    HarnessActionButton(
      title: localization.string(.harnessActionRetry), isPrimary: isPrimary, action: onRetry
    )
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : Theme.Opacity.disabled)
  }
}

/// バナー右端の閉じるボタン。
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

private struct HarnessActionButton: View {
  let title: String
  let isPrimary: Bool
  /// 会話を止める操作（危険色の文字で示す）。
  var isDestructive = false
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Text(verbatim: title)
        .font(isPrimary ? Font.theme.harnessButtonPrimary : Font.theme.harnessButton)
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, Theme.Layout.harnessButtonPadX)
        .frame(height: Theme.Layout.harnessButtonHeight)
        .background(buttonBackground)
        .overlay(
          RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius)
            .stroke(
              isPrimary ? Color.clear : Color.theme.surface2,
              lineWidth: Theme.Stroke.hairline)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .fixedSize()
  }

  private var foregroundColor: Color {
    if isPrimary { return Color.theme.onAccent }
    return isDestructive ? Color.theme.danger : Color.theme.textPrimary
  }

  private var buttonBackground: Color {
    if isPrimary {
      return isHovered ? Color.theme.accentBright : Color.theme.accentPrimary
    }
    return isHovered ? Color.theme.hoverFill : Color.theme.bgSunken
  }
}
