import Foundation

/// 回復待ち・全候補枯渇の停止の上端バナー。親の回復待ち、子の回復待ち（最も早く回復する子を代表に示す）、
/// 親の停止の順に 1 つだけ出す。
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

  /// 表示中の上端バナー。ストリームでは接続のバナー、回復待ち・停止、一時エラーの順に 1 つだけ出す。
  var displayedBanner: HarnessStreamBanner? {
    guard case .stream(let connectionBanner) = screenMode else { return screenMode.banner }
    return connectionBanner ?? liveFallbackBanner ?? transientHandoffBanner
  }

  /// 停止の通知を閉じる。バナーが消えれば、投影の調停がバナー内の焦点を退避する。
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
    let role = child.role.map { HarnessTextSanitizer.sanitizeTitle($0) }
    switch (isViewingChild, role) {
    case (true, let role?):
      return .formatStrings(.harnessBannerRecoveryWaitSelfRole, [child.id, role])
    case (true, nil):
      return .formatString(.harnessBannerRecoveryWaitSelf, child.id)
    case (false, let role?):
      return .formatStrings(.harnessBannerRecoveryWaitChildRole, [child.id, role])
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

  /// `（最短 42m・回復後に自動再開）`。回復時刻を過ぎていれば `（まもなく再確認）`。
  private func autoResumeSuffix(_ wait: HarnessRecoveryWaitSnapshot) -> HarnessDisplayText {
    guard let at = wait.earliestRecoveryAt else {
      return .key(.harnessBannerRecoveryAutoResumeUnknown)
    }
    return .remaining(
      resetsAt: at, format: .harnessBannerRecoveryAutoResume,
      elapsed: .key(.harnessBannerRecoverySoon))
  }

  /// `（最短 42m）`。回復時刻を過ぎていれば `（まもなく再確認）`。
  private func earliestSuffix(_ wait: HarnessRecoveryWaitSnapshot) -> HarnessDisplayText {
    guard let at = wait.earliestRecoveryAt else { return .raw("") }
    return .remaining(
      resetsAt: at, format: .harnessBannerRecoveryEarliest,
      elapsed: .key(.harnessBannerRecoverySoon))
  }
}
