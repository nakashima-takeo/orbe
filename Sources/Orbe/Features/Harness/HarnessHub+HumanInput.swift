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
      let limit = owner == .tab ? retryLimit ?? stoppedRetryLimit() : nil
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

  private func stoppedRetryLimit() -> HarnessAgyManualRetry.Limit? {
    let root = rootSession
    guard root.kind == .agy, root.turn == nil, root.recoveryWait == nil,
      rootExhaustedStopBanner != nil || root.state(hasPermission: false) == .failed,
      let launch = fallbackLaunchContext()
    else { return nil }
    return evaluateCurrent(root, policy: sessionPlan(for: root, launch: launch).policy).retryLimit
  }

  func send(_ delivery: HarnessDelivery, retryLimit: HarnessAgyManualRetry.Limit? = nil) {
    guard !closing else { return }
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
