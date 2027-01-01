import Foundation

extension HarnessHub {
  @discardableResult
  func submitHuman(_ text: String, retryLimit: HarnessAgyManualRetry.Limit? = nil) -> Bool {
    guard !closing else { return false }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    store?.appendInputHistory(cwd: cwd, text: text)

    if let slash = HarnessSlashInput(trimmed), slash.name == "model" {
      handleSlashModel(argument: slash.argument)
    } else {
      let limit = owner == .tab ? retryLimit ?? pendingRetryLimit() : nil
      send(utterance(text), retryLimit: limit)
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

  func recordStoppedRetry(phase: FallbackPhase = .launch) {
    recordPendingAgyRetry(source: .stopped, phase: phase)
  }

  func recordExplicitAgyRetry() {
    recordPendingAgyRetry(source: .explicitSelection, phase: .launch)
  }

  private func recordPendingAgyRetry(source: PendingAgyRetrySource, phase: FallbackPhase) {
    pendingAgyRetry = nil
    guard owner == .tab else { return }
    let root = rootSession
    guard root.kind == .agy, let adapter = root.connection?.adapterCommand,
      let launch = fallbackLaunchContext()
    else { return }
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
      evaluateCurrent(root, policy: plan.policy).retryLimit == pending.retry.limit
    else { return nil }
    return pending.retry.limit
  }

  func send(_ delivery: HarnessDelivery, retryLimit: HarnessAgyManualRetry.Limit? = nil) {
    guard !closing else { return }
    pendingAgyRetry = nil
    releaseRootRecoveryWaitForNewInput()
    rootSession.enqueue(delivery: delivery, answers: nil, startsTurn: true, retryLimit: retryLimit)
    notify(.sessionsChanged)
  }

  func sendNow(_ queuedInputId: UUID) {
    guard !closing else { return }
    rootSession.sendNow(queuedInputId)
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
