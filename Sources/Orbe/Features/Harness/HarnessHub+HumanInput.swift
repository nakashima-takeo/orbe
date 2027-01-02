import Foundation

extension HarnessHub {
  @discardableResult
  func submitHuman(_ text: String) -> Bool {
    receive(text) { send($0) }
  }

  // 利用上限の回復を待っている途中のターンは、捨てずに続ける。
  func queueHuman(_ text: String, id: UUID) -> Bool {
    if let slash = HarnessSlashInput(text), slash.name == "model", slash.argument != nil,
      modelSwitchBlocker != nil
    {
      return false
    }
    return receive(text) { enqueue($0, id: id) }
  }

  func resumeQueued(_ instructions: [QueuedInstruction]) {
    rootSession.insertBeforeQueued(
      instructions.map {
        HarnessInboxItem(id: $0.id, delivery: utterance($0.text), startsTurn: true)
      })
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

  func send(_ delivery: HarnessDelivery, id: UUID = UUID()) {
    guard !closing else { return }
    releaseRootRecoveryWait()
    enqueue(delivery, id: id)
  }

  private func enqueue(_ delivery: HarnessDelivery, id: UUID) {
    rootSession.enqueue(id: id, delivery: delivery, answers: nil, startsTurn: true)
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
