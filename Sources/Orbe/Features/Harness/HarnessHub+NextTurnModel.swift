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
    setNextTurnPhase(.applying)
    let outcome = await switchRoot(to: next)
    guard !closing else { return .handled }
    switch outcome {
    case .switched(_, let model):
      recordManualSelection(next.selection, model: model)
      rootExhaustedStopBanner = nil
      pruneVerifiedModelChoicesIfInactive()
      notify(.sessionsChanged)
    case .cancelled, .aborted, .notSelected:
      setNextTurnPhase(.waiting)
    case .rejected(let reason):
      settleNextTurnFailure(next.selection, reason: reason)
    }
    return .handled
  }

  func isRunning(_ selection: HarnessModelTargetSelection) -> Bool {
    selection.matches(kind: rootSession.kind, model: rootSession.currentModel)
  }

  private func updateNextTurnModel(_ next: HarnessNextTurnModel?) {
    nextTurnModel = next
    flushDatabaseIfReady()
    notify(.sessionsChanged)
  }

  private func setNextTurnPhase(_ phase: HarnessNextTurnModel.Phase) {
    nextTurnModel?.phase = phase
    notify(.sessionsChanged)
  }

  private func switchRoot(to next: HarnessNextTurnModel) async -> SessionHandoffOutcome {
    let root = rootSession
    let selection = next.selection
    guard selection.kind == root.kind, let model = selection.modelId else {
      return await executeSessionHandoff(
        SessionHandoffSpec(
          session: root, targetKind: selection.kind, initialModel: selection.modelId,
          initialModelMode: selection.initialModelMode, effort: next.effortChoice,
          trigger: .manual))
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

  private func settleNextTurnFailure(_ selection: HarnessModelTargetSelection, reason: String) {
    let root = rootSession
    guard root.hasStartingInbox else {
      setNextTurnPhase(.waiting)
      return
    }
    let changesCLI = selection.kind != root.kind
    let entry = HarnessModelEntry(
      result: .failed, requested: selection.modelId ?? selection.kind.rawValue,
      current: root.currentModel,
      options: changesCLI ? [] : root.currentModelChoice?.options ?? [], error: reason)
    stopRootBeforeTurn(recording: .model(entry)) { returnsInput in
      nextTurnModel?.phase = .failed(.init(changesCLI: changesCLI, returnsInput: returnsInput))
    }
  }
}
