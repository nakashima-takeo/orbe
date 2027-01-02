import Foundation

extension HarnessHub {
  var defersModelSelection: Bool {
    isRootTurnActive || (nextTurnModel != nil && rootSession.recoveryWait == nil)
  }

  var cliSelectionBlocker: HarnessParentHandoffBlocker? {
    defersModelSelection
      ? modelSwitchBlocker.map(HarnessParentHandoffBlocker.init) : parentHandoffBlocker
  }

  func hasInputReservedForNextTurnModel(_ session: HarnessSession) -> Bool {
    session.isRoot && nextTurnModel != nil
      && session.inbox.contains { $0.startsTurn && $0.delivery.kind.isUserInput }
  }

  func selectNextTurnModel(_ selection: HarnessModelTargetSelection) {
    updateNextTurnModel(isRunning(selection) ? nil : HarnessNextTurnModel(selection: selection))
  }

  func setNextTurnEffort(_ effort: String) {
    var next = nextTurnModel
    next?.effort = effort
    updateNextTurnModel(next)
  }

  func dismissNextTurnFailure() {
    guard case .failed = nextTurnModel?.phase else { return }
    setNextTurnPhase(.waiting)
  }

  func releaseNextTurnModelIfRunning() {
    guard let next = nextTurnModel, isRunning(next.selection) else { return }
    if let effort = next.effort {
      rootSession.setDesiredEffort(effort, awaitingNextTurn: true)
    }
    updateNextTurnModel(nil)
  }

  func applyNextTurnModel(_ session: HarnessSession) async -> HarnessPreTurnOutcome {
    guard session.isRoot, nextTurnModel != nil else { return .proceed }
    guard !closing, !session.stopped, session.hasStartingInbox else { return .handled }
    releaseNextTurnModelIfRunning()
    guard let next = nextTurnModel else { return .proceed }
    _ = await apply(next, isStopped: { !session.hasStartingInbox })
    return .handled
  }

  func handOffTurn(
    _ session: HarnessSession, budget: ActiveTurnBudget
  ) async -> HarnessTurnHandling {
    guard let next = nextTurnModel, let turn = session.turn else { return .notApplicable }
    let isStopped = { turn.cancelled != nil || turn.forcedFailureReason != nil }
    while isApprovalPolicySwitching, !isStopped() {
      await waitForApprovalPolicySwitchToFinish()
    }
    let previousKind = session.kind
    switch await apply(next, carrying: budget, isStopped: isStopped) {
    case .applied:
      session.fallbackCycle = FallbackCycleLedger()
      return .continueTurn(
        session.kind == previousKind ? .modelSwitched(.userSelection) : .handedOff(.userSelection))
    case .stopped:
      return .notApplicable
    case .failed:
      return .finish(.cancelled(.modelSwitchFailed))
    }
  }

  private enum ApplyResult {
    case applied
    case stopped
    case failed
  }

  private func apply(
    _ next: HarnessNextTurnModel, carrying turn: ActiveTurnBudget? = nil, isStopped: () -> Bool
  ) async -> ApplyResult {
    setNextTurnPhase(.applying)
    let outcome = isStopped() ? .cancelled : await switchRoot(to: next, carrying: turn)
    guard !closing else { return .stopped }
    switch outcome {
    case .switched(_, let model):
      pendingAgyRetry = nil
      recordManualSelection(next.selection, model: model)
      rootExhaustedStopBanner = nil
      pruneVerifiedModelChoicesIfInactive()
      if turn == nil { recordExplicitAgyRetry() }
      notify(.sessionsChanged)
      return .applied
    case .rejected(let reason) where !isStopped():
      closeOpenGroups(for: rootSession)
      recordNextTurnFailure(next.selection, reason: reason, stopsTurn: turn != nil)
      return .failed
    case .cancelled, .aborted, .notSelected, .rejected:
      setNextTurnPhase(.waiting)
      return .stopped
    }
  }

  func isRunning(_ selection: HarnessModelTargetSelection) -> Bool {
    selection.matches(kind: rootSession.kind, model: rootSession.currentModel)
  }

  private func updateNextTurnModel(_ next: HarnessNextTurnModel?) {
    nextTurnModel = next
    flushDatabaseIfReady()
    notify(.sessionsChanged)
  }

  func setNextTurnPhase(_ phase: HarnessNextTurnModel.Phase) {
    nextTurnModel?.phase = phase
    notify(.sessionsChanged)
  }

  private func switchRoot(
    to next: HarnessNextTurnModel, carrying turn: ActiveTurnBudget?
  ) async -> SessionHandoffOutcome {
    let root = rootSession
    let selection = next.selection
    guard selection.kind == root.kind, let model = selection.modelId else {
      return await executeSessionHandoff(
        SessionHandoffSpec(
          session: root, targetKind: selection.kind, initialModel: selection.modelId,
          initialModelMode: selection.initialModelMode, effort: next.effortChoice,
          trigger: .manual, inProgressTurn: turn))
    }
    guard let conn = root.connection else { return .cancelled }
    guard let choice = root.currentModelChoice,
      choice.options.contains(where: { $0.value == model })
    else {
      return .rejected(HarnessMessages.modelNotInOptions(model))
    }
    let command = HarnessModelSwitchCommand(
      session: root, connection: conn, choice: choice, model: model, effort: next.effortChoice,
      trigger: nil)
    switch await switchModel(command, recording: { nextTurnModel = nil }) {
    case .applied(let actual):
      return .switched(kind: root.kind, model: actual)
    case .superseded, .topSessionExited:
      return .cancelled
    case .failed(let error):
      return .rejected(
        HarnessTextSanitizer.sanitizeErrorMessage(
          HarnessSession.describeError(error), fallback: "モデルの切り替えに失敗しました。"))
    }
  }

  private func recordNextTurnFailure(
    _ selection: HarnessModelTargetSelection, reason: String, stopsTurn: Bool
  ) {
    let root = rootSession
    let changesCLI = selection.kind != root.kind
    let entry = HarnessModelEntry(
      result: .failed, requested: selection.modelId ?? selection.kind.rawValue,
      current: root.currentModel,
      options: changesCLI ? [] : root.currentModelChoice?.options ?? [], error: reason)
    stopRoot(recording: .model(entry)) { returnsInput in
      nextTurnModel?.phase = .failed(
        .init(changesCLI: changesCLI, returnsInput: returnsInput, stopsTurn: stopsTurn))
    }
  }
}
