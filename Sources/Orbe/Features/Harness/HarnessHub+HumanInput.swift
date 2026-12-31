import Foundation

extension HarnessHub {
  @discardableResult
  func submitHuman(_ text: String) -> Bool {
    guard !closing else { return false }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    store?.appendInputHistory(cwd: cwd, text: text)

    if let slash = HarnessSlashInput(trimmed), slash.name == "model" {
      handleSlashModel(argument: slash.argument)
    } else {
      send(utterance(text))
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

  func send(_ delivery: HarnessDelivery) {
    guard !closing else { return }
    releaseRootRecoveryWaitForNewInput()
    rootSession.enqueue(delivery: delivery, answers: nil, startsTurn: true)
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
