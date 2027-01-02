import Foundation

extension HarnessHub {
  enum PendingAgyRetrySource: Equatable {
    case stopped
    case explicitSelection
  }

  struct PendingAgyRetry: Equatable {
    let source: PendingAgyRetrySource
    let retry: HarnessAgyManualRetry
  }

  @discardableResult
  func submitHuman(_ text: String, retryLimit: HarnessAgyManualRetry.Limit? = nil) -> Bool {
    receive(text) {
      let limit = owner == .tab ? retryLimit ?? pendingRetryLimit() : nil
      send($0, retryLimit: limit)
    }
  }

  // 利用上限の回復を待っている途中のターンは、捨てずに続ける。
  func queueHuman(_ text: String, id: UUID) -> Bool {
    if let slash = HarnessSlashInput(text), slash.name == "model", slash.argument != nil,
      modelSwitchBlocker != nil
        || (!defersModelSelection && (rootSession.recoveryWait != nil || !inquiries.isEmpty))
    {
      return false
    }
    return receive(text) {
      if rootSession.recoveryWait == nil, !queuesHumanInput, !rootSession.hasStartingInbox,
        !hasActiveOrWaitingWork
      {
        send($0, id: id, retryLimit: owner == .tab ? pendingRetryLimit() : nil)
      } else {
        enqueue($0, id: id)
      }
    }
  }

  func resumeQueued(_ instructions: [QueuedInstruction]) {
    rootSession.insertBeforeQueued(
      instructions.map {
        HarnessInboxItem(id: $0.id, delivery: utterance($0.text), startsTurn: true)
      })
  }

  func sendRestoredQueued(_ instruction: QueuedInstruction) {
    let limit = owner == .tab ? pendingRetryLimit() : nil
    send(utterance(instruction.text), id: instruction.id, retryLimit: limit)
  }

  func cancelQueued(_ id: UUID) -> Bool {
    guard !closing, rootSession.cancelInput(id) else { return false }
    if let wait = rootSession.recoveryWait, wait.inProgressTurn == nil,
      !rootSession.hasStartingInbox
    {
      releaseRootRecoveryWait()
    }
    notify(.sessionsChanged)
    return true
  }

  private func receive(_ text: String, deliver: (HarnessDelivery) -> Void) -> Bool {
    guard !closing else { return false }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    store?.appendInputHistory(cwd: cwd, text: text)

    if let slash = HarnessSlashInput(trimmed), slash.name == "model" {
      handleSlashModel(argument: slash.argument)
    } else {
      deliver(utterance(text))
    }
    return true
  }

  func utterance(_ text: String) -> HarnessDelivery {
    if let slash = HarnessSlashInput(text.trimmingCharacters(in: .whitespacesAndNewlines)),
      HarnessIdentifier.isValidSkillName(slash.name),
      case .available(let skill) = contextProvider.resolveSkill(name: slash.name)
    {
      return HarnessMessages.humanSkill(shown: text, skill: skill, args: slash.argument)
    }
    return HarnessMessages.humanMessage(text)
  }

  func recordStoppedRetry(phase: HarnessFallbackPhase = .launch) {
    recordPendingAgyRetry(source: .stopped, phase: phase)
  }

  func recordExplicitAgyRetry() {
    recordPendingAgyRetry(source: .explicitSelection, phase: .launch)
  }

  private func recordPendingAgyRetry(source: PendingAgyRetrySource, phase: HarnessFallbackPhase) {
    let previous = pendingAgyRetry
    pendingAgyRetry = nil
    guard owner == .tab else { return }
    let root = rootSession
    guard root.kind == .agy, let adapter = root.connection?.adapterCommand,
      let launch = fallbackLaunchContext()
    else { return }
    if source == .stopped, let previous, previous.source == .explicitSelection,
      adapter.hasSameTarget(as: previous.retry.adapter)
    {
      let launchPlan = sessionPlan(for: root, launch: launch, phase: .launch)
      if !launchPlan.defersAgyConnection,
        let launchLimit = evaluateCurrent(root, policy: launchPlan.policy).retryLimit,
        launchLimit.isCovered(by: previous.retry.limit)
      {
        pendingAgyRetry = previous
        return
      }
    }
    let plan = sessionPlan(for: root, launch: launch, phase: phase)
    guard !plan.defersAgyConnection,
      let limit = evaluateCurrent(root, policy: plan.policy).retryLimit
    else { return }
    pendingAgyRetry = .init(
      source: source, retry: .init(adapter: adapter, model: root.currentModel, limit: limit))
  }

  private func pendingRetryLimit() -> HarnessAgyManualRetry.Limit? {
    let root = rootSession
    guard root.kind == .agy, root.turn == nil, let pending = pendingAgyRetry,
      root.connection?.adapterCommand.hasSameTarget(as: pending.retry.adapter) == true,
      let launch = fallbackLaunchContext()
    else { return nil }
    if pending.source == .stopped {
      guard root.recoveryWait == nil, !canRootResumeWithoutManualRetry(launch: launch)
      else { return nil }
    }
    let plan = sessionPlan(for: root, launch: launch)
    guard !plan.defersAgyConnection,
      let currentLimit = evaluateCurrent(root, policy: plan.policy).retryLimit,
      currentLimit.isCovered(by: pending.retry.limit)
    else { return nil }
    return currentLimit
  }

  func send(
    _ delivery: HarnessDelivery, id: UUID = UUID(),
    retryLimit: HarnessAgyManualRetry.Limit? = nil
  ) {
    guard !closing else { return }
    pendingAgyRetry = nil
    releaseRootRecoveryWait()
    enqueue(delivery, id: id, retryLimit: retryLimit)
  }

  private func enqueue(
    _ delivery: HarnessDelivery, id: UUID, retryLimit: HarnessAgyManualRetry.Limit? = nil
  ) {
    rootSession.enqueue(
      id: id, delivery: delivery, answers: nil, startsTurn: true, retryLimit: retryLimit)
    notify(.sessionsChanged)
  }

  func sendNow(_ queuedInputId: UUID) {
    guard acceptsSteering else { return }
    releaseNextTurnModelIfRunning()
    guard let kind = nextTurnModel?.selection.kind else {
      rootSession.sendNow(queuedInputId)
      return
    }
    let commands =
      kind == rootSession.kind
      ? rootSession.cliCommands : kind.cliCommands(from: storedCommands(for: kind))
    guard rootSession.beginHandoff(sending: queuedInputId, using: commands) else { return }
    cancelPermissionHooks { $0 == rootSession.id }
    setNextTurnPhase(.applying)
  }

  private func handleSlashModel(argument: String?) {
    if let argument, !argument.isEmpty {
      Task { @MainActor [weak self] in _ = await self?.setModel(argument, origin: .manual) }
      return
    }
    let choice = rootSession.currentModelChoice
    rootSession.appendCommitted(
      .model(
        HarnessModelEntry(
          result: .listed,
          requested: nil,
          current: rootSession.currentModel ?? choice?.currentValue,
          options: choice?.options ?? [],
          error: nil
        )
      )
    )
    notify(.sessionsChanged)
  }
}
