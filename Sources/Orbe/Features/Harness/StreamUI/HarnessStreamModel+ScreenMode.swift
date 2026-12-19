import Foundation

/// `HarnessStreamModel` の画面モード導出（タブ本体の結合状態から状態パネル・ドラフト・ストリームとバナーを決める）。
extension HarnessStreamModel {
  func deriveScreenMode(from body: HarnessTabBody) -> HarnessStreamScreenMode {
    switch body.binding {
    case .dormant:
      return .statePanel(.dormant)
    case .fresh(_, _, let failure):
      if body.isConnecting { return .stream(banner: nil) }
      guard let failure else { return .draft(banner: nil) }
      if case .allFallbackCandidatesUnavailable(let recoveryAt, let adapterOnly) = failure {
        return .draft(
          banner: fallbackUnavailableBanner(
            earliestRecoveryAt: recoveryAt, hasAdapterProblemOnly: adapterOnly))
      }
      return .stream(banner: freshFailureBanner(failure))
    case .saved(_, let failure):
      return .stream(banner: savedBanner(isConnecting: body.isConnecting, failure: failure))
    case .live:
      return .stream(banner: nil)
    case .failed(let reason, let snapshot):
      if snapshot != nil {
        let message: HarnessDisplayText =
          reason.hasPrefix("ACP プロセス")
          ? .raw(reason)
          : .formatString(.harnessBannerFatal, reason)
        return .stream(
          banner: HarnessStreamBanner(
            tone: .danger,
            isConnecting: false,
            message: message,
            primaryAction: .reconnect,
            secondaryAction: nil
          ))
      }
      return .statePanel(.fatal(reason: reason))
    case .unavailable(let reason):
      return .statePanel(.unavailable(reason))
    }
  }

  private func savedBanner(
    isConnecting: Bool,
    failure: HarnessConnectFailure?
  ) -> HarnessStreamBanner {
    if isConnecting {
      return HarnessStreamBanner(
        tone: .neutral, isConnecting: true, message: .key(.harnessBannerResuming),
        primaryAction: nil, secondaryAction: nil)
    }
    switch failure {
    case nil:
      return HarnessStreamBanner(
        tone: .neutral, isConnecting: false, message: .key(.harnessBannerSavedDisconnected),
        primaryAction: .reconnect, secondaryAction: nil)
    case .adapterNotInstalled(let kind):
      let message: HarnessDisplayText =
        kind.map { .formatString(.harnessBannerAdapterMissingKind, $0.rawValue) }
        ?? .key(.harnessBannerAdapterMissingAll)
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false, message: message,
        primaryAction: .configureAdapter(kind), secondaryAction: .retryConnect)
    case .adapterSetupRequired(let error):
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false, message: .adapterError(error),
        primaryAction: .configureAdapter(error.focusKind), secondaryAction: .retryConnect)
    case .other(let detail):
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false,
        message: .formatString(.harnessBannerResumeFailed, detail),
        primaryAction: .retryConnect, secondaryAction: nil)
    case .allFallbackCandidatesUnavailable:
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false, message: .key(.harnessBannerFallbackExhausted),
        primaryAction: .retryConnect, secondaryAction: nil)
    }
  }

  /// 全候補不可のドラフト上端バナー。アダプタ起因だけならアダプタ設定と再試行、それ以外は Usage とモデルの選び直しを示す。
  func fallbackUnavailableBanner(
    earliestRecoveryAt: Date?,
    hasAdapterProblemOnly: Bool
  ) -> HarnessStreamBanner {
    if hasAdapterProblemOnly {
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false, message: .key(.harnessBannerFallbackAdapterOnly),
        primaryAction: .configureAdapter(nil), secondaryAction: .retryFreshSubmit,
        dismissAction: .returnToDraft)
    }
    let remaining = HarnessUsagePresentation.formatResetRemaining(
      resetsAt: earliestRecoveryAt, now: usageStore?.now() ?? Date())
    return HarnessStreamBanner(
      tone: .danger, isConnecting: false,
      message: remaining.map { .formatString(.harnessBannerFallbackExhaustedRecovery, $0) }
        ?? .key(.harnessBannerFallbackExhausted),
      primaryAction: .selectModel, secondaryAction: .openUsagePopover,
      dismissAction: .returnToDraft)
  }

  /// 初回接続の失敗バナー。再試行は入力欄の内容を送り直し、閉じるとドラフトへ戻る。
  private func freshFailureBanner(_ failure: HarnessConnectFailure) -> HarnessStreamBanner {
    switch failure {
    case .adapterNotInstalled(let kind):
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false,
        message: .adapterError(
          kind.map(HarnessAdapterError.adapterNotInstalled) ?? .noAdapterInstalled),
        primaryAction: .configureAdapter(kind), secondaryAction: .retryFreshSubmit,
        dismissAction: .returnToDraft)
    case .adapterSetupRequired(let error):
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false, message: .adapterError(error),
        primaryAction: .configureAdapter(error.focusKind), secondaryAction: .retryFreshSubmit,
        dismissAction: .returnToDraft)
    case .other(let detail):
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false,
        message: .formatString(.harnessBannerFreshConnectFailed, detail),
        primaryAction: .retryFreshSubmit, secondaryAction: .openModelPalette,
        dismissAction: .returnToDraft)
    case .allFallbackCandidatesUnavailable(let recoveryAt, let adapterOnly):
      return fallbackUnavailableBanner(
        earliestRecoveryAt: recoveryAt, hasAdapterProblemOnly: adapterOnly)
    }
  }
}
