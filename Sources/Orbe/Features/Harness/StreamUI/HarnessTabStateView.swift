import SwiftUI

/// 中央状態パネル（休眠・接続中・未接続・アダプタ未導入・接続失敗・致命終了・利用不可）と上部接続バナー。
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
      if let detail = detailText, !detail.isEmpty {
        Text(verbatim: detail)
          .font(Font.theme.harnessStateBody)
          .lineSpacing(
            Theme.Typography.harnessStateBody.extraLeading(lineHeight: Theme.Typography.lineBody)
          )
          .foregroundStyle(Color.theme.textSecondary)
          .multilineTextAlignment(.center)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let pending = pendingFirstInput, !pending.isEmpty {
        pendingFirstInputPreview(pending)
      }
      actionRow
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
    case .connecting:
      StatusGlyphView(kind: .working, size: Theme.Space.bar)
    case .freshDisconnected:
      StatusGlyphView(kind: .idle, size: Theme.Space.bar)
    case .adapterMissing, .adapterSetupRequired:
      MarkGlyph(kind: .warning, width: Theme.Space.bar, color: Color.theme.conflict)
    case .connectFailed, .fatal, .unavailable:
      MarkGlyph(kind: .errorCircle, width: Theme.Space.bar, color: Color.theme.danger)
    }
  }

  private var titleText: String {
    switch kind {
    case .dormant:
      localization.string(.harnessStateDormantTitle)
    case .connecting:
      localization.string(.harnessStateConnectingTitle)
    case .freshDisconnected:
      localization.string(.harnessStateDisconnectedTitle)
    case .adapterMissing(let kind, _):
      kind.map { localization.format(.harnessStateKindAdapterMissingTitle, $0.rawValue) }
        ?? localization.string(.harnessStateNoAdapterTitle)
    case .adapterSetupRequired, .connectFailed:
      localization.string(.harnessStateConnectFailedTitle)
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

  private var detailText: String? {
    switch kind {
    case .dormant:
      localization.string(.harnessStateDormantDetail)
    case .connecting:
      localization.string(.harnessStateConnectingDetail)
    case .freshDisconnected:
      localization.string(.harnessStateDisconnectedDetail)
    case .adapterMissing(let kind, _):
      kind.map { localization.format(.harnessStateKindAdapterMissingDetail, $0.rawValue) }
        ?? localization.string(.harnessStateNoAdapterDetail)
    case .adapterSetupRequired(_, let message, _), .connectFailed(let message, _):
      message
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

  private var pendingFirstInput: String? {
    switch kind {
    case .connecting(let text), .freshDisconnected(let text), .adapterMissing(_, let text),
      .adapterSetupRequired(_, _, let text), .connectFailed(_, let text):
      text
    case .dormant, .fatal, .unavailable:
      nil
    }
  }

  @ViewBuilder
  private var actionRow: some View {
    switch kind {
    case .dormant, .connecting, .unavailable:
      EmptyView()
    case .freshDisconnected:
      HarnessActionButton(
        title: localization.string(.harnessActionConnect), isPrimary: true,
        action: actions.onRetryConnect)
    case .adapterMissing(let agentKind, _), .adapterSetupRequired(let agentKind, _, _):
      HStack(spacing: Theme.Space.step) {
        HarnessActionButton(
          title: localization.string(.harnessActionConfigureAdapter), isPrimary: true,
          action: { actions.onOpenAdapterSettings(agentKind) })
        HarnessActionButton(
          title: localization.string(.harnessActionRetry), isPrimary: false,
          action: actions.onRetryConnect)
      }
      .padding(.top, Theme.Space.tick)
    case .connectFailed:
      HarnessActionButton(
        title: localization.string(.harnessActionRetry), isPrimary: true,
        action: actions.onRetryConnect)
    case .fatal:
      HarnessActionButton(
        title: localization.string(.harnessActionReconnect), isPrimary: true,
        action: actions.onRetryConnect)
    }
  }

  private func pendingFirstInputPreview(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      Text(localization.string(.harnessPendingFirstInputLabel))
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.textMuted)
      Text(verbatim: text)
        .font(Font.theme.harnessLogBodyCode)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(4)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(localization.string(.harnessPendingFirstInputHint))
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
    }
    .padding(Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.theme.harnessCodeBg)
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .stroke(Color.theme.surface1, lineWidth: Theme.Stroke.hairline)
    )
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row))
  }

  private func combineDetail(_ guidance: String, reason: String) -> String {
    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? guidance : "\(guidance)\n\(trimmed)"
  }
}

/// 過去ログ閲覧中・再開中・致命終了後の履歴表示上に重ねる上部バナー。
struct HarnessStreamBannerView: View {
  let banner: HarnessStreamBanner
  let actions: HarnessStreamActions
  var onDismissTransientError: () -> Void = {}

  @Environment(\.localization) private var localization

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      bannerGlyph
      Text(banner.message.resolve(with: localization))
        .font(Font.theme.harnessLogBodyProse)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(2)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let secondary = banner.secondaryAction {
        actionButton(secondary, isPrimary: false)
      }
      if let primary = banner.primaryAction {
        actionButton(primary, isPrimary: true)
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
    case .dismissTransientError:
      HarnessActionButton(
        title: localization.string(.harnessTransientErrorDismiss), isPrimary: false,
        action: onDismissTransientError)
    }
  }
}

private struct HarnessActionButton: View {
  let title: String
  let isPrimary: Bool
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Text(verbatim: title)
        .font(isPrimary ? Font.theme.harnessButtonPrimary : Font.theme.harnessButton)
        .foregroundStyle(isPrimary ? Color.theme.onAccent : Color.theme.textPrimary)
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

  private var buttonBackground: Color {
    if isPrimary {
      return isHovered ? Color.theme.accentBright : Color.theme.accentPrimary
    }
    return isHovered ? Color.theme.hoverFill : Color.theme.bgSunken
  }
}
