import Foundation

/// `HarnessStreamModel` の画面モード導出（タブ本体の結合状態から状態パネルかストリームかとバナーを決める）。
extension HarnessStreamModel {
  func deriveScreenMode(from body: HarnessTabBody) -> HarnessStreamScreenMode {
    switch body.binding {
    case .dormant:
      return .statePanel(.dormant)
    case .fresh(let failure):
      if body.isConnecting {
        return .statePanel(.connecting(pendingFirstInput: body.pendingFirstInput))
      }
      switch failure {
      case nil:
        return .statePanel(.freshDisconnected(pendingFirstInput: body.pendingFirstInput))
      case .adapterNotInstalled(let kind):
        return .statePanel(
          .adapterMissing(kind: kind, pendingFirstInput: body.pendingFirstInput))
      case .adapterSetupRequired(let kind, let message):
        return .statePanel(
          .adapterSetupRequired(
            kind: kind, message: message, pendingFirstInput: body.pendingFirstInput))
      case .other(let message):
        return .statePanel(
          .connectFailed(message: message, pendingFirstInput: body.pendingFirstInput))
      }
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
    case .adapterSetupRequired(let kind, let detail):
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false, message: .raw(detail),
        primaryAction: .configureAdapter(kind), secondaryAction: .retryConnect)
    case .other(let detail):
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false,
        message: .formatString(.harnessBannerResumeFailed, detail),
        primaryAction: .retryConnect, secondaryAction: nil)
    }
  }
}
