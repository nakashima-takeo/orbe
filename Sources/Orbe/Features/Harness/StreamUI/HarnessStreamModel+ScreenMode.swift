import Foundation

extension HarnessStreamModel {
  func deriveScreenMode(from body: HarnessTabBody) -> HarnessStreamScreenMode {
    switch body.binding {
    case .dormant:
      return .statePanel(.dormant)
    case .fresh(_, _, let failure):
      if body.isConnecting { return .stream(banner: nil) }
      guard let failure else { return .draft(banner: nil) }
      let banner = freshFailureBanner(failure)
      if home?.isPresented == true { return .draft(banner: banner) }
      switch failure {
      case .allFallbackCandidatesUnavailable, .repositoryUntrusted: return .draft(banner: banner)
      case .adapterNotInstalled, .adapterSetupRequired, .folderMissing, .other:
        return .stream(banner: banner)
      }
    case .saved(_, let failure):
      return .stream(banner: savedBanner(isConnecting: body.isConnecting, failure: failure))
    case .awaitingJob:
      return .stream(
        banner: HarnessStreamBanner(
          tone: .neutral, isConnecting: true, message: .key(.harnessBannerAwaitingJob),
          primaryAction: nil, secondaryActions: []))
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
            secondaryActions: []
          ))
      }
      return .statePanel(.fatal(reason: reason))
    case .unavailable(let reason):
      return .statePanel(.unavailable(reason))
    }
  }

  func deriveTrustRequest(from body: HarnessTabBody) -> HarnessTrustRequest? {
    guard !body.isConnecting else { return nil }
    switch body.binding {
    case .fresh(_, _, .repositoryUntrusted(let target)):
      return HarnessTrustRequest(target: target, start: .fresh)
    case .saved(_, .repositoryUntrusted(let target)):
      return HarnessTrustRequest(target: target, start: .resume)
    case .dormant, .fresh, .saved, .awaitingJob, .live, .failed, .unavailable:
      return nil
    }
  }

  private func savedBanner(
    isConnecting: Bool,
    failure: HarnessConnectFailure?
  ) -> HarnessStreamBanner? {
    if isConnecting {
      return HarnessStreamBanner(
        tone: .neutral, isConnecting: true, message: .key(.harnessBannerResuming),
        primaryAction: nil, secondaryActions: [])
    }
    switch failure {
    case nil:
      return HarnessStreamBanner(
        tone: .neutral, isConnecting: false, message: .key(.harnessBannerSavedDisconnected),
        primaryAction: .reconnect, secondaryActions: [])
    case .adapterNotInstalled(let kind):
      let message: HarnessDisplayText =
        kind.map { .formatString(.harnessBannerAdapterMissingKind, $0.rawValue) }
        ?? .key(.harnessBannerAdapterMissingAll)
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false, message: message,
        primaryAction: .configureAdapter(kind), secondaryActions: [.retryConnect])
    case .adapterSetupRequired(let error):
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false, message: .adapterError(error),
        primaryAction: .configureAdapter(error.focusKind), secondaryActions: [.retryConnect])
    case .folderMissing(let folder):
      return HarnessStreamBanner(
        tone: .neutral, isConnecting: false,
        message: .formatString(
          .harnessBannerSavedFolderMissing, HarnessSettingsContext.abbreviateHomePath(folder)),
        primaryAction: .reconnect, secondaryActions: [])
    case .repositoryUntrusted:
      return nil
    case .other(let detail):
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false,
        message: .formatString(.harnessBannerResumeFailed, detail),
        primaryAction: .retryConnect, secondaryActions: [])
    case .allFallbackCandidatesUnavailable:
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false, message: .key(.harnessBannerFallbackExhausted),
        primaryAction: .retryConnect, secondaryActions: [])
    }
  }

  func fallbackUnavailableBanner(
    earliestRecoveryAt: Date?,
    hasAdapterProblemOnly: Bool
  ) -> HarnessStreamBanner {
    if hasAdapterProblemOnly {
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false, message: .key(.harnessBannerFallbackAdapterOnly),
        primaryAction: .configureAdapter(nil), secondaryActions: [.retryFreshSubmit],
        dismissAction: .returnToDraft)
    }
    let message: HarnessDisplayText = .key(.harnessBannerFallbackExhausted)
    return HarnessStreamBanner(
      tone: .danger, isConnecting: false,
      message: earliestRecoveryAt.map {
        .remaining(
          resetsAt: $0, format: .harnessBannerFallbackExhaustedRecovery, elapsed: message)
      } ?? message,
      primaryAction: .selectModel, secondaryActions: [.openUsagePopover],
      dismissAction: .returnToDraft)
  }

  private func freshFailureBanner(_ failure: HarnessConnectFailure) -> HarnessStreamBanner? {
    switch failure {
    case .adapterNotInstalled(let kind):
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false,
        message: .adapterError(
          kind.map(HarnessAdapterError.adapterNotInstalled) ?? .noAdapterInstalled),
        primaryAction: .configureAdapter(kind), secondaryActions: [.retryFreshSubmit],
        dismissAction: .returnToDraft)
    case .adapterSetupRequired(let error):
      return HarnessStreamBanner(
        tone: .warning, isConnecting: false, message: .adapterError(error),
        primaryAction: .configureAdapter(error.focusKind), secondaryActions: [.retryFreshSubmit],
        dismissAction: .returnToDraft)
    case .folderMissing(let folder):
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false,
        message: .formatString(
          .harnessBannerFreshFolderMissing, HarnessSettingsContext.abbreviateHomePath(folder)),
        primaryAction: .retryFreshSubmit, secondaryActions: [], dismissAction: .returnToDraft)
    case .repositoryUntrusted:
      return nil
    case .other(let detail):
      return HarnessStreamBanner(
        tone: .danger, isConnecting: false,
        message: .formatString(.harnessBannerFreshConnectFailed, detail),
        primaryAction: .retryFreshSubmit, secondaryActions: [.openModelPalette],
        dismissAction: .returnToDraft)
    case .allFallbackCandidatesUnavailable(let recoveryAt, let adapterOnly):
      return fallbackUnavailableBanner(
        earliestRecoveryAt: recoveryAt, hasAdapterProblemOnly: adapterOnly)
    }
  }
}
