import Foundation

extension HarnessStreamModel {
  var liveFallbackBanner: HarnessStreamBanner? {
    if let root = sessions.first(where: { $0.id == rootSessionId }), let wait = root.recoveryWait {
      let actions: [HarnessStreamBanner.Action] =
        hasActiveInquiry
        ? [.openUsagePopover, .interruptConversation]
        : [.openUsagePopover, .selectModel, .interruptConversation]
      return HarnessStreamBanner(
        tone: .warning, isConnecting: true,
        message: .joined(
          separator: "", [.key(.harnessBannerRecoveryWaitRoot), autoResumeSuffix(wait)]),
        primaryAction: nil,
        secondaryActions: actions)
    }
    if let banner = childRecoveryWaitBanner() { return banner }
    return rootExhaustedStop.map(exhaustedStopBanner)
  }

  var displayedBanner: HarnessStreamBanner? {
    guard case .stream(let connectionBanner) = screenMode else { return screenMode.banner }
    return connectionBanner ?? nextTurnFailureBanner ?? liveFallbackBanner ?? transientHandoffBanner
  }

  func dismissNextTurnFailure() {
    guard nextTurnFailureBanner != nil else { return }
    let before = captureRuntimeSyncBefore()
    nextTurnModel?.phase = .waiting
    liveHub?.dismissNextTurnFailure()
    finishRuntimeSync(from: before)
  }

  private var nextTurnFailureBanner: HarnessStreamBanner? {
    guard let nextTurnModel, case .failed(let failure) = nextTurnModel.phase else { return nil }
    let selection = nextTurnModel.selection
    let model = selection.modelId.map { HarnessTextSanitizer.sanitizeTitle($0) }
    let message: HarnessDisplayText =
      failure.changesCLI
      ? .formatString(.harnessBannerNextTurnConnectFailed, selection.kind.rawValue)
      : .formatString(.harnessBannerNextTurnSwitchFailed, model ?? selection.kind.rawValue)
    let guidance: HarnessDisplayText = .key(
      failure.returnsInput
        ? .harnessBannerNextTurnInputReturned : .harnessBannerNextTurnContinue)
    return HarnessStreamBanner(
      tone: .danger, isConnecting: false, message: .joined(separator: "", [message, guidance]),
      primaryAction: nil, secondaryActions: [], dismissAction: .dismissNextTurnFailure)
  }

  func dismissExhaustedStopBanner() {
    guard rootExhaustedStop != nil else { return }
    let before = captureRuntimeSyncBefore()
    rootExhaustedStop = nil
    liveHub?.dismissRootExhaustedStopBanner()
    finishRuntimeSync(from: before)
  }

  private func childRecoveryWaitBanner() -> HarnessStreamBanner? {
    let waiting = sessions.filter { $0.parentId != nil && $0.recoveryWait != nil }
    guard
      let child = waiting.min(by: { lhs, rhs in
        let lhsAt = lhs.recoveryWait?.earliestRecoveryAt ?? .distantFuture
        let rhsAt = rhs.recoveryWait?.earliestRecoveryAt ?? .distantFuture
        return lhsAt == rhsAt ? lhs.seq < rhs.seq : lhsAt < rhsAt
      }),
      let wait = child.recoveryWait
    else { return nil }
    let isViewingChild = activeDisplayedSessionId == child.id
    var parts: [HarnessDisplayText] = [
      childWaitText(child, isViewingChild: isViewingChild),
      isViewingChild ? autoResumeSuffix(wait) : earliestSuffix(wait),
    ]
    if waiting.count > 1 {
      parts.append(.formatCount(.harnessBannerRecoveryOthers, waiting.count - 1))
    }
    var actions: [HarnessStreamBanner.Action] = [.openUsagePopover, .interruptConversation]
    if !isViewingChild {
      actions.insert(.inspectSession(sessionId: child.id, label: child.id), at: 0)
    }
    return HarnessStreamBanner(
      tone: .warning, isConnecting: true, message: .joined(separator: "", parts),
      primaryAction: nil, secondaryActions: actions)
  }

  private func childWaitText(
    _ child: HarnessStreamSessionSummary,
    isViewingChild: Bool
  ) -> HarnessDisplayText {
    let agent = child.agent.map { HarnessTextSanitizer.sanitizeTitle($0) }
    switch (isViewingChild, agent) {
    case (true, let agent?):
      return .formatStrings(.harnessBannerRecoveryWaitSelfAgent, [child.id, agent])
    case (true, nil):
      return .formatString(.harnessBannerRecoveryWaitSelf, child.id)
    case (false, let agent?):
      return .formatStrings(.harnessBannerRecoveryWaitChildAgent, [child.id, agent])
    case (false, nil):
      return .formatString(.harnessBannerRecoveryWaitChild, child.id)
    }
  }

  private func exhaustedStopBanner(_ detail: HarnessFallbackExhaustedDetail) -> HarnessStreamBanner
  {
    let isPinned = liveHub?.rootSession.autoFallbackDisabled == true
    let message: HarnessDisplayText = .key(
      isPinned ? .harnessBannerPinnedStop : .harnessBannerExhaustedStop)
    return HarnessStreamBanner(
      tone: .danger, isConnecting: false,
      message: detail.earliestRecoveryAt.map {
        .joined(
          separator: "",
          [
            message,
            .remaining(resetsAt: $0, format: .harnessBannerRecoveryEarliest, elapsed: .raw("")),
          ])
      } ?? message,
      primaryAction: hasActiveInquiry ? nil : .selectModel, secondaryActions: [.openUsagePopover],
      dismissAction: .dismissExhaustedStopBanner)
  }

  private func autoResumeSuffix(_ wait: HarnessRecoveryWaitSnapshot) -> HarnessDisplayText {
    guard let at = wait.earliestRecoveryAt else {
      return .key(.harnessBannerRecoveryAutoResumeUnknown)
    }
    return .remaining(
      resetsAt: at, format: .harnessBannerRecoveryAutoResume,
      elapsed: .key(.harnessBannerRecoverySoon))
  }

  private func earliestSuffix(_ wait: HarnessRecoveryWaitSnapshot) -> HarnessDisplayText {
    guard let at = wait.earliestRecoveryAt else { return .raw("") }
    return .remaining(
      resetsAt: at, format: .harnessBannerRecoveryEarliest,
      elapsed: .key(.harnessBannerRecoverySoon))
  }
}
