import Foundation

extension HarnessSession {
  var acceptsSteering: Bool {
    guard !stopped, let turn else { return false }
    return turn.isAwaitingResponse && turn.cancelled == nil && turn.forcedFailureReason == nil
  }

  func sendNow(_ itemId: UUID) {
    guard acceptsSteering, let turn, let index = inbox.firstIndex(where: { $0.id == itemId }),
      inbox[index].isSendNowTarget
    else { return }
    if runsOnlyBetweenTurns(inbox[index].delivery) {
      deferToNextTurn(itemId)
    } else {
      inbox[index].sendNow = .steering
      steerNext(in: turn)
    }
    host?.onSessionStateChanged(self)
  }

  func holdingSteering(
    _ answer: @MainActor () async -> HarnessACPPermissionOutcome
  ) async -> HarnessACPPermissionOutcome {
    guard let turn else { return await answer() }
    turn.unansweredPermissions += 1
    let outcome = await answer()
    turn.unansweredPermissions -= 1
    // 接続は回答の直後に割り込みを書くので、回答を返す前に渡す。
    if self.turn === turn { steerNext(in: turn) }
    return outcome
  }

  func closeSteering(of turn: HarnessTurnState) async {
    turn.isAwaitingResponse = false
    steerNext(in: turn)
    host?.onSessionStateChanged(self)
    guard turn.steeringItemId != nil else { return }
    await withCheckedContinuation { turn.steeringSettled = $0 }
  }

  private func runsOnlyBetweenTurns(_ delivery: HarnessDelivery) -> Bool {
    guard !kind.runsOwnCommandsDuringTurn, let command = delivery.cliCommandInput,
      !command.name.contains("/")
    else { return false }
    return command.prompt(using: cliCommands).hasPrefix("/")
  }

  private func deferToNextTurn(_ itemId: UUID) {
    guard let index = inbox.firstIndex(where: { $0.id == itemId }) else { return }
    var item = inbox.remove(at: index)
    item.sendNow = .afterTurn
    insertBeforeQueued([item])
  }

  private func steerNext(in turn: HarnessTurnState) {
    guard turn.steeringItemId == nil else { return }
    let steering = inbox.filter { $0.sendNow == .steering }
    guard let next = steering.first else { return }
    guard acceptsSteering, let connection else {
      for item in steering { deferToNextTurn(item.id) }
      return
    }
    // 接続に渡した発言は、CLI に書く前でも取り消せず、保存した予約からも消えている。
    guard turn.unansweredPermissions == 0 else { return }
    turn.steeringItemId = next.id
    host?.onSessionStateChanged(self)
    let prompt = HarnessMessages.formatTurnPrompt(
      [next.delivery], cliCommands: cliCommands, mcpNames: mcpConnectionNames)
    connection.steer(prompt) { [weak self] outcome in
      MainActor.assumeIsolated { self?.settleSteering(next, outcome: outcome, in: turn) }
    }
  }

  private func settleSteering(
    _ item: HarnessInboxItem, outcome: HarnessACPSteerOutcome, in turn: HarnessTurnState
  ) {
    turn.steeringItemId = nil
    if inbox.contains(where: { $0.id == item.id }) {
      switch outcome {
      case .accepted: commitSteered(item, in: turn)
      case .declined: deferToNextTurn(item.id)
      }
    }
    steerNext(in: turn)
    host?.onSessionStateChanged(self)
    guard turn.steeringItemId == nil else { return }
    turn.steeringSettled?.resume()
    turn.steeringSettled = nil
  }

  private func commitSteered(_ item: HarnessInboxItem, in turn: HarnessTurnState) {
    inbox.removeAll { $0.id == item.id }
    turn.steeredDeliveries.append(item.delivery)
    appendCommitted(.delivered(items: [HarnessDeliveredItem(from: item.delivery)]))
    if isRoot, let host { emitUserPromptSubmitHooks([item.delivery], host: host) }
  }
}
