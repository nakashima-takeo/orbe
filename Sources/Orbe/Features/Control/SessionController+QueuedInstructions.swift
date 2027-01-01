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
  // 会話が閉じたことは、タブの会話が替わる前に届く。
  func forgetQueue(of conversation: QueuedConversation, leaving tab: WorkspaceTab? = nil) {
    let isHeld = store.allTabs().contains {
      $0.tab !== tab && $0.tab.queuedConversation == conversation
    }
    if !isHeld { queuedInstructions.removeAll(of: conversation) }
  }
}
