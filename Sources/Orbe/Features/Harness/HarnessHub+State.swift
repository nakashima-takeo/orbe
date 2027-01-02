import Foundation
import OrbeJobCore

extension HarnessSessionState {
  var isWorkingState: Bool {
    switch self {
    case .connecting, .working, .waitingRecovery, .waitingChild, .waitingParent:
      true
    case .permission, .waitingUser, .done, .cancelled, .failed, .idle:
      false
    }
  }

  var isActiveExecution: Bool {
    switch self {
    case .connecting, .working, .waitingRecovery:
      true
    case .permission, .waitingUser, .waitingParent, .waitingChild, .done, .cancelled, .failed,
      .idle:
      false
    }
  }

  var isWaitingInput: Bool {
    switch self {
    case .permission, .waitingUser:
      true
    case .connecting, .working, .waitingRecovery, .waitingParent, .waitingChild, .done, .cancelled,
      .failed, .idle:
      false
    }
  }

  var requiresCloseConfirmation: Bool {
    isWorkingState || isWaitingInput
  }
}

extension HarnessHub {
  var originEnvironment: [String: String] {
    switch origin {
    case .manual: [:]
    case .job: [JobEnvironmentName.workspace.rawValue: workspaceId.uuidString]
    }
  }

  var sessions: [HarnessSessionSnapshot] {
    sessionList.map { session in
      session.snapshot(hasPermission: inquiryQueue.hasPermission(forSession: session.id))
    }
  }

  func sessionSnapshot(id: String) -> HarnessSessionSnapshot? {
    guard let session = sessionById[id] else { return nil }
    return session.snapshot(hasPermission: inquiryQueue.hasPermission(forSession: id))
  }

  var isModelSwitching: Bool { !closing && rootSession.configChange == .model }
  var isApprovalPolicySwitching: Bool { !closing && approvalPolicySwitchTarget != nil }

  var isChangingRootModel: Bool {
    let root = rootSession
    return root.configChange == .model || root.isReplacingConnection
      || root.recoveryWait?.isProbing == true || nextTurnModel?.phase == .applying
  }

  var modelSwitchBlocker: HarnessModelSwitchBlocker? {
    if closing { return .closing }
    let root = rootSession
    if root.configChange == .effort { return .effortChanging }
    if isChangingRootModel { return .switching }
    if isApprovalPolicySwitching { return .approvalPolicySwitching }
    if root.process != .ready || root.connection == nil { return .notReady }
    return nil
  }

  var isRootTurnActive: Bool {
    let root = rootSession
    return root.turn != nil || root.hasPendingTurnContinuation
      || (root.hasStartingInbox && root.recoveryWait == nil)
  }

  var approvalPolicySwitchBlocker: HarnessApprovalPolicySwitchBlocker? {
    if closing { return .closing }
    if isApprovalPolicySwitching { return .switching }
    let root = rootSession
    if sessionList.contains(where: {
      $0.configChange == .model || $0.isReplacingConnection
        || $0.recoveryWait?.activeVerifyKind != nil
    }) {
      return .modelSwitching
    }
    if root.configChange == .effort { return .effortChanging }
    if root.process != .ready || root.connection == nil { return .notReady }
    return nil
  }

  var isParentHandoffInProgress: Bool {
    !closing && rootSession.connectionReplacement?.purpose == .handoff
  }

  var parentHandoffBlocker: HarnessParentHandoffBlocker? {
    if let blocker = modelSwitchBlocker { return HarnessParentHandoffBlocker(blocker) }
    if !inquiryQueue.isEmpty { return .pendingInquiries }
    let hasNonQuiescentDescendant = sessionList.dropFirst().contains { session in
      session.turn != nil || session.hasStartingInbox || session.hasPendingTurnContinuation
        || !session.waits.isEmpty || !session.heldReports.isEmpty
        || session.isPreTurnApprovalSyncing || session.isAdapterInUse
        || session.recoveryWait != nil
    }
    if !rootSession.waits.isEmpty || !groupTracker.isEmpty || !stoppingSessions.isEmpty
      || hasNonQuiescentDescendant
    {
      return .activeChildrenOrWaits
    }
    return nil
  }

  var hasRunningNextTurnApprovalSession: Bool {
    guard !closing else { return false }
    return sessionList.contains { session in
      session.kind.approvalModeAppliesOnNextTurn
        && session.turn != nil
        && session.turn?.cancelled == nil
        && session.turn?.forcedFailureReason == nil
    }
  }

  var hasUnappliedStrictApprovalDowngrade: Bool {
    guard !closing, approvalPolicy != .never else { return false }
    return sessionList.contains { session in
      guard session.kind.approvalModeAppliesOnNextTurn,
        let turn = session.turn,
        turn.cancelled == nil,
        turn.forcedFailureReason == nil,
        let startedMode = turn.startedApprovalMode
      else { return false }
      return session.kind.effectiveApprovalPolicy(forACPMode: startedMode) == .never
    }
  }

  var hasRunningTurn: Bool {
    guard !closing else { return false }
    return sessionList.contains { session in
      session.turn != nil || session.opening || session.isConnecting || session.hasStartingInbox
        || session.hasPendingTurnContinuation || session.recoveryWait != nil
        || session.effortQuery != nil
    }
  }

  var queuesHumanInput: Bool {
    guard !closing else { return false }
    let root = rootSession
    return root.turn != nil || root.hasPendingTurnContinuation || root.configChange != nil
      || root.isReplacingConnection || isApprovalPolicySwitching || root.process != .ready
  }

  var canSendRestoredQueued: Bool {
    guard !closing, rootSession.recoveryWait == nil else { return false }
    if nextTurnModel?.phase == .applying, rootSession.turn == nil { return true }
    return !queuesHumanInput && !rootSession.hasStartingInbox
  }

  var acceptsSteering: Bool { !closing && rootSession.acceptsSteering }

  var queuedHumanInputs: [HarnessQueuedInput] {
    guard !closing else { return [] }
    let root = rootSession
    let queued: [HarnessInboxItem]
    if queuesHumanInput || root.recoveryWait != nil {
      queued = root.inbox
    } else {
      queued = root.hasStartingInbox ? root.inboxSplitForNextTurn().rest : []
    }
    return queued.filter(\.delivery.kind.isUserInput).map {
      HarnessQueuedInput(
        id: $0.id, shown: $0.delivery.shown, isSendNowTarget: $0.isSendNowTarget,
        isBeingSent: $0.id == root.turn?.steeringItemId)
    }
  }

  var hasActiveOrWaitingWork: Bool {
    guard !closing else { return false }
    if !inquiries.isEmpty { return true }
    return sessions.contains { $0.state.requiresCloseConfirmation }
  }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    (sessionList + stoppingSessions).contains { $0.isKindInUse(kind) }
  }

  var hasAnyAdapterInUse: Bool {
    (sessionList + stoppingSessions).contains(where: \.isAdapterInUse)
  }

  var deadlockedChildIds: [String] {
    guard inquiryQueue.isEmpty else { return [] }
    let allQuiescent = sessionList.allSatisfy { session in
      session.turn == nil && !session.opening && session.process != .connecting
        && !session.hasStartingInbox && !session.hasPendingTurnContinuation
        && session.recoveryWait == nil
        && !session.waits.contains { if case .user = $0 { true } else { false } }
    }
    guard allQuiescent else { return [] }
    return sessionList.filter { $0.waits.contains(.parent) }.map(\.id)
  }

  var liveProgresses: [HarnessSessionLiveProgress] {
    sessionList.map { session in
      session.liveProgress(hasPermission: inquiryQueue.hasPermission(forSession: session.id))
    }
  }

  func liveProgress(forSession id: String) -> HarnessSessionLiveProgress? {
    guard let session = sessionById[id] else { return nil }
    return session.liveProgress(hasPermission: inquiryQueue.hasPermission(forSession: id))
  }

  func liveThoughtExcerpt(forSession id: String) -> String? {
    guard let session = sessionById[id] else { return nil }
    return session.liveThoughtExcerpt(hasPermission: inquiryQueue.hasPermission(forSession: id))
  }

  func syncLiveProgressBaseline() {
    let current = now()
    var next: [String: HarnessSessionLiveProgress] = [:]
    next.reserveCapacity(sessionList.count)
    for session in sessionList {
      session.syncActivityStartedAt(now: current)
      let hasPermission = inquiryQueue.hasPermission(forSession: session.id)
      next[session.id] = session.liveProgress(hasPermission: hasPermission)
    }
    lastLiveProgressById = next
  }

  func emitLiveProgressIfChanged(for session: HarnessSession) {
    let hasPermission = inquiryQueue.hasPermission(forSession: session.id)
    let progress = session.liveProgress(hasPermission: hasPermission)
    guard lastLiveProgressById[session.id] != progress else { return }
    lastLiveProgressById[session.id] = progress
    notify(.liveProgressChanged(progress))
  }
}

extension HarnessHub {
  func onRootStartingInboxEnqueued() {
    setUnreadCompletion(false)
  }

  func onSessionPendingChanged(_ session: HarnessSession, emitsLiveProgress: Bool) {
    guard !closing else { return }
    if emitsLiveProgress {
      emitLiveProgressIfChanged(for: session)
    }
    notify(.pendingChanged(sessionId: session.id))
  }

  func onSessionStateChanged(_ session: HarnessSession) {
    guard !closing else { return }
    notify(.sessionsChanged)
  }

  func onSessionConnectionChanged() {
    onConnectionChanged?()
  }

  func onSessionConnected(_ session: HarnessSession, modelChoice: HarnessModelChoice?) {
    guard !closing, let connection = session.connection else { return }
    recordModelChoice(
      modelChoice, from: connection.probeSource, validity: connection.cacheValidity)
    recordOpeningEffort(of: session)
    recordAvailableCommands(of: session)
    flushDatabaseIfReady()
  }

  func onSessionConfigUpdated(_ session: HarnessSession, modelChoice: HarnessModelChoice?) {
    guard !closing, let connection = session.connection else { return }
    recordModelChoice(
      modelChoice, from: connection.probeSource, validity: connection.cacheValidity)
    recordReportedEffort(of: session)
    if session.kind == .claude, modelChoice == nil { onQuotaModelHintsSourceChanged?() }
    flushDatabaseIfReady()
    notify(.sessionsChanged)
  }
}
