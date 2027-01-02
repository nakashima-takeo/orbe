import Foundation

enum HarnessSetEffortResult: Equatable, Sendable {
  case changed
  case rejected(String)
}

enum HarnessEffortChangeBlocker: Equatable, Sendable {
  case closing
  case notReady
  case modelSwitching
  case approvalPolicySwitching
  case effortChanging

  var isChangingConfig: Bool { self == .modelSwitching || self == .effortChanging }

  var message: String {
    switch self {
    case .closing: "会話は終了しています。"
    case .notReady: "親セッションが接続完了状態ではないため effort を変更できません。"
    case .modelSwitching: "モデル切替または親 CLI の切り替えを実行中のため effort を変更できません。"
    case .approvalPolicySwitching: "承認ポリシーの切替を実行中のため effort を変更できません。"
    case .effortChanging: "effort の変更を実行中のため変更できません。"
    }
  }
}

extension HarnessHub {
  func installationGeneration(for kind: HarnessAgentKind) -> UInt64 {
    installationGenerationProvider?(kind) ?? 0
  }

  func effortPolicy(
    for kind: HarnessAgentKind, connected: HarnessProbeSource?
  ) -> HarnessEffortPolicy {
    effortPolicyProvider?(kind, connected) ?? HarnessEffortPolicy()
  }

  var effortChangeBlocker: HarnessEffortChangeBlocker? {
    if closing { return .closing }
    let root = rootSession
    if root.configChange == .effort { return .effortChanging }
    if isChangingRootModel { return .modelSwitching }
    if isApprovalPolicySwitching { return .approvalPolicySwitching }
    if root.process != .ready || root.connection == nil { return .notReady }
    return nil
  }

  func setEffort(_ value: String) async -> HarnessSetEffortResult {
    if let blocker = effortChangeBlocker { return .rejected(blocker.message) }
    if let nextTurnModel {
      guard nextTurnModel.selection.modelId != nil else { return Self.unlistedEffort(value) }
      setNextTurnEffort(value)
      return .changed
    }
    let root = rootSession
    guard let conn = root.connection, let reported = conn.reportedConfig().effort,
      reported.options.option(value) != nil
    else { return Self.unlistedEffort(value) }
    let awaitsNextTurn =
      root.turn != nil || root.hasPendingTurnContinuation || root.hasStartingInbox
      || root.recoveryWait != nil
    guard !awaitsNextTurn, value != reported.value else {
      saveDesiredEffort(value, awaitingNextTurn: awaitsNextTurn)
      return .changed
    }
    return await changeEffort(on: conn) {
      try await conn.sendEffort(value)
      return value
    }
  }

  private static func unlistedEffort(_ value: String) -> HarnessSetEffortResult {
    let safeValue =
      HarnessTextSanitizer.sanitizeOptionalTitle(
        value, limit: HarnessTextSanitizer.defaultTitleLimit) ?? "（空）"
    return .rejected("effort「\(safeValue)」は現在の選択肢に存在しません。")
  }

  func restoreDefaultEffort() async -> HarnessSetEffortResult {
    if let blocker = effortChangeBlocker { return .rejected(blocker.message) }
    let root = rootSession
    guard !isRootTurnActive, let conn = root.connection else {
      return .rejected("親セッションのターン進行中または開始待ち中は effort を既定に戻せません。")
    }
    let reported = conn.reportedConfig()
    guard let effort = reported.effort else { return .changed }
    switch root.effortRule(
      .modelSwitch(nil, currentEffort: root.desiredEffort), connected: conn.probeSource
    ).decision(kind: root.kind, model: reported.model)
    {
    case .keep:
      return .changed
    case .send(let value) where value == effort.value:
      saveDesiredEffort(value)
      return .changed
    case .send, .sendRequired, .sendCLISetting:
      return await changeEffort(on: conn) { try await root.applyEffortAfterModel(on: conn) }
    }
  }

  func confirmCurrentModel() async -> HarnessSetEffortResult {
    if let blocker = effortChangeBlocker { return .rejected(blocker.message) }
    let root = rootSession
    guard modelSwitchBlocker == nil, root.connection != nil else {
      return .rejected("親セッションのターン進行中または開始待ち中は effort を既定に戻せません。")
    }
    pauseRecoveryWaitForManualSwitch(root)
    let result = await restoreDefaultEffort()
    guard case .changed = result else {
      resumePausedRecoveryWait(root)
      return result
    }
    withDatabaseBatch {
      nextTurnModel = nil
      settleRecoveryWaitAfterManualSwitch(root)
    }
    pendingAgyRetry = nil
    reevaluateRootExhaustedStopState()
    recordExplicitAgyRetry()
    notify(.sessionsChanged)
    root.reconcile()
    return .changed
  }

  func sendEffortBeforeTurn(_ session: HarnessSession) async -> Bool {
    guard session.effortAwaitsNextTurn, let conn = session.connection else { return false }
    let outcome = await changeConfig(.effort, of: session, on: conn) {
      if let effort = session.pendingEffort {
        try await conn.sendEffortAcceptingRejection(effort)
      }
    }
    if case .applied = outcome {
      session.setDesiredEffort(session.desiredEffort, awaitingNextTurn: false)
    }
    onSessionStateChanged(session)
    return true
  }

  func recordReportedEffort(of session: HarnessSession) {
    guard !closing, let conn = session.connection else { return }
    let reported = conn.reportedConfig()
    guard let model = reported.model else { return }
    onEffortObserved?(
      .reported(
        kind: session.kind, model: model, effort: reported.effort, connectedAt: conn.startedAt,
        source: conn.probeSource, validity: conn.cacheValidity))
  }

  func recordOpeningEffort(of session: HarnessSession) {
    guard !closing, let conn = session.connection else { return }
    onEffortObserved?(
      .opened(source: conn.probeSource, effort: conn.openingEffort, validity: conn.cacheValidity))
    recordReportedEffort(of: session)
  }

  private func saveDesiredEffort(_ effort: String?, awaitingNextTurn: Bool = false) {
    rootSession.setDesiredEffort(effort, awaitingNextTurn: awaitingNextTurn)
    flushDatabaseIfReady()
    notify(.sessionsChanged)
  }

  private func changeEffort(
    on conn: HarnessACPConnection, _ send: @MainActor () async throws -> String?
  ) async -> HarnessSetEffortResult {
    let root = rootSession
    switch await changeConfig(.effort, of: root, on: conn, send) {
    case .applied(let effort):
      saveDesiredEffort(effort)
      root.reconcile()
      return .changed
    case .superseded:
      if !closing { notify(.sessionsChanged) }
      root.reconcile()
      return .rejected(HarnessEffortChangeBlocker.closing.message)
    case .topSessionExited:
      return .rejected(HarnessEffortChangeBlocker.closing.message)
    case .failed(let error):
      notify(.sessionsChanged)
      root.reconcile()
      return .rejected(
        HarnessTextSanitizer.sanitizeErrorMessage(
          HarnessSession.describeError(error), fallback: "effort の変更に失敗しました。"))
    }
  }
}
