import Foundation

extension HarnessSession {
  var acceptsSteering: Bool {
    guard !stopped, let turn else { return false }
    return turn.isAwaitingResponse && !turn.isHandingOff && turn.cancelled == nil
      && turn.forcedFailureReason == nil
  }

  func sendNow(_ itemId: UUID) {
    guard acceptsSteering, let turn, let index = sendNowTargetIndex(itemId) else { return }
    if !kind.runsOwnCommandsDuringTurn, isCLICommand(inbox[index].delivery, in: cliCommands) {
      deferToNextTurn(itemId)
    } else {
      inbox[index].sendNow = .steering
      steerNext(in: turn)
    }
    host?.onSessionStateChanged(self)
  }

  func beginHandoff(sending itemId: UUID, using commands: [HarnessCLICommand]) -> Bool {
    guard acceptsSteering, let turn, let index = sendNowTargetIndex(itemId) else { return false }
    guard !isCLICommand(inbox[index].delivery, in: commands) else {
      deferToNextTurn(itemId)
      host?.onSessionStateChanged(self)
      return false
    }
    var item = inbox.remove(at: index)
    item.sendNow = .steering
    let lastSteering = inbox.lastIndex { $0.sendNow == .steering }
    inbox.insert(item, at: max(index, lastSteering.map { $0 + 1 } ?? 0))
    turn.isHandingOff = true
    cancelConnection()
    return true
  }

  func deliverHandedOffInputs() -> [HarnessDelivery] {
    inbox.filter { $0.sendNow == .steering }.map(deliverSteered)
  }

  func deferSteeringToNextTurn() {
    for item in inbox where item.sendNow == .steering { deferToNextTurn(item.id) }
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

  private func sendNowTargetIndex(_ itemId: UUID) -> Int? {
    inbox.firstIndex { $0.id == itemId && $0.isSendNowTarget }
  }

  private func isCLICommand(
    _ delivery: HarnessDelivery, in commands: [HarnessCLICommand]
  ) -> Bool {
    guard let command = delivery.cliCommandInput, !command.name.contains("/") else { return false }
    return command.prompt(using: commands).hasPrefix("/")
  }

  private func deferToNextTurn(_ itemId: UUID) {
    guard let index = inbox.firstIndex(where: { $0.id == itemId }) else { return }
    var item = inbox.remove(at: index)
    item.sendNow = .afterTurn
    insertBeforeQueued([item])
  }

  private func steerNext(in turn: HarnessTurnState) {
    guard turn.steeringItemId == nil, !turn.isHandingOff,
      let next = inbox.first(where: { $0.sendNow == .steering })
    else { return }
    guard acceptsSteering, let connection else {
      deferSteeringToNextTurn()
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
      case .accepted: turn.steeredDeliveries.append(deliverSteered(item))
      case .declined: if !turn.isHandingOff { deferToNextTurn(item.id) }
      }
    }
    steerNext(in: turn)
    host?.onSessionStateChanged(self)
    guard turn.steeringItemId == nil else { return }
    turn.steeringSettled?.resume()
    turn.steeringSettled = nil
  }

  private func deliverSteered(_ item: HarnessInboxItem) -> HarnessDelivery {
    inbox.removeAll { $0.id == item.id }
    appendCommitted(.delivered(items: [HarnessDeliveredItem(from: item.delivery)]))
    if isRoot, let host { emitUserPromptSubmitHooks([item.delivery], host: host) }
    return item.delivery
  }
}
