import Foundation

/// 親への利用者入力の受付と `/` コマンドの解釈。
extension HarnessHub {
  func submitHuman(_ text: String) {
    guard !closing else { return }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    store?.appendInputHistory(cwd: cwd, text: text)

    if let slash = Self.parseSlashCommand(trimmed) {
      if slash.command == "model" {
        handleSlashModel(argument: slash.argument)
        return
      }
      if HarnessCatalogIdentifier.isValidSkillName(slash.command),
        case .available(let skill) = contextProvider.resolveSkill(
          name: slash.command,
          callerRole: nil
        )
      {
        let delivery = HarnessMessages.humanSkill(shown: text, skill: skill, args: slash.argument)
        releaseRootRecoveryWaitForNewInput()
        rootSession.enqueue(delivery: delivery, answers: nil, startsTurn: true)
        notify(.sessionsChanged)
        return
      }
    }

    releaseRootRecoveryWaitForNewInput()
    rootSession.enqueue(
      delivery: HarnessMessages.humanMessage(text),
      answers: nil,
      startsTurn: true
    )
    notify(.sessionsChanged)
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

  private struct SlashCommand {
    let command: String
    let argument: String?
  }

  private static func parseSlashCommand(_ text: String) -> SlashCommand? {
    guard text.hasPrefix("/") else { return nil }
    let body = text.dropFirst()
    guard let first = body.first, !first.isWhitespace else { return nil }
    if let spaceIndex = body.firstIndex(where: \.isWhitespace) {
      let command = String(body[..<spaceIndex])
      let rest = body[spaceIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
      return SlashCommand(command: command, argument: rest.isEmpty ? nil : rest)
    }
    return SlashCommand(command: String(body), argument: nil)
  }
}
