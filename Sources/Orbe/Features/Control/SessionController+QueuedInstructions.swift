import Foundation

extension WorkspaceTab {
  var queuedConversation: QueuedConversation? {
    switch body {
    case .terminal(let body): body.agentSlot.identity.map(QueuedConversation.terminal)
    case .harness(let body): .harness(body.conversationId)
    }
  }
}

extension SessionController {
  func queuedInstructions(of tab: WorkspaceTab) -> [QueuedInstruction] {
    tab.queuedConversation.map { queuedInstructions.instructions(of: $0) } ?? []
  }

  // 保存から先に消す。送ってから消すと、その間に Orbe が終了したときに 2 回送られる。
  func sendQueuedInstruction(to tab: WorkspaceTab) {
    guard !isTerminatingHarness, let body = tab.terminalBody, body.agent.hasCompletedTurn,
      body.instructionRefusal == nil, let conversation = tab.queuedConversation,
      let next = queuedInstructions.instructions(of: conversation).first,
      (try? queuedInstructions.remove(next.id, from: conversation)) != nil
    else { return }
    body.beginNextTurn(with: next.text)
  }

  func cancelQueuedInstruction(_ id: UUID, of tab: WorkspaceTab) throws -> Bool {
    let isRefused = MainActor.assumeIsolated { tab.harnessBody?.refusesCancel(of: id) } ?? false
    guard !isRefused, let conversation = tab.queuedConversation else { return false }
    let wasSaved = try queuedInstructions.remove(id, from: conversation)
    let wasWaiting = MainActor.assumeIsolated { tab.harnessBody?.cancelQueued(id) } ?? false
    return wasSaved || wasWaiting
  }

  // 会話が閉じたことは、タブの会話が替わる前に届く。
  func forgetQueue(of conversation: QueuedConversation, leaving tab: WorkspaceTab? = nil) {
    let isHeld = store.allTabs().contains {
      $0.tab !== tab && $0.tab.queuedConversation == conversation
    }
    if !isHeld { queuedInstructions.removeAll(of: conversation) }
  }
}
