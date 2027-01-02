import Foundation

enum ConversationStart: Equatable {
  case started
  case blocked(String?, stateChangedAt: Date? = nil)
  case failed(String, stateChangedAt: Date? = nil)
  case timedOut
}

struct ConversationStartWait {
  let tab: WorkspaceTab
  let resume: (ConversationStart) -> Void
}

extension SessionController {
  @MainActor
  func conversationStart(
    of tab: WorkspaceTab, terminalLimit: Duration
  ) async -> ConversationStart {
    if let settled = settledStart(of: tab) { return settled }
    let id = UUID()
    let limit = tab.terminalBody.map { _ in
      Task {
        try? await Task.sleep(for: terminalLimit)
        settle(id, .timedOut)
      }
    }
    defer { limit?.cancel() }
    return await withCheckedContinuation { continuation in
      conversationStartWaits[id] = ConversationStartWait(tab: tab) {
        continuation.resume(returning: $0)
      }
    }
  }

  func whenConversationStarts(in tab: WorkspaceTab, _ onStart: @escaping () -> Void) {
    unconfirmedStarts[tab.id] = onStart
    confirmStart(of: tab)
  }

  private func confirmStart(of tab: WorkspaceTab) {
    guard store.workspaceIndex(of: tab) != nil else { return unconfirmedStarts[tab.id] = nil }
    guard unconfirmedStarts[tab.id] != nil, settledStart(of: tab) == .started else { return }
    unconfirmedStarts.removeValue(forKey: tab.id)?()
  }

  func settleConversationStarts(after change: SessionChange) {
    let changed: [WorkspaceTab]
    switch change {
    case .tab(_, let tab): changed = [tab]
    case .tabsClosed(let tabs): changed = tabs
    default: return
    }
    for (id, wait) in conversationStartWaits where changed.contains(where: { $0 === wait.tab }) {
      if let settled = settledStart(of: wait.tab) { settle(id, settled) }
    }
    for tab in changed { confirmStart(of: tab) }
  }

  private func settle(_ id: UUID, _ start: ConversationStart) {
    conversationStartWaits.removeValue(forKey: id)?.resume(start)
  }

  private func settledStart(of tab: WorkspaceTab) -> ConversationStart? {
    guard store.workspaceIndex(of: tab) != nil else {
      return .failed(localization.string(.conversationStartTabClosed))
    }
    return switch tab.body {
    case .terminal(let body): settledStart(of: body)
    case .harness(let body): settledStart(of: body)
    }
  }

  private func settledStart(of body: TerminalTabBody) -> ConversationStart? {
    if case .launchFailed = body.terminal.status {
      return TerminalStatusNotice(body.terminal.status).map { .failed($0.text(localization)) }
    }
    if body.hasEndedShell { return .failed(localization.string(.conversationStartAgentExited)) }
    return switch body.agentState {
    case "working", "done": .started
    case "waiting": body.agentSlot.identity == nil ? .blocked(nil) : .started
    default: nil
    }
  }

  private func settledStart(of body: HarnessTabBody) -> ConversationStart? {
    if case .live = body.binding { return .started }
    guard !body.isConnecting else { return nil }
    if case .unavailable(let reason) = body.binding { return .failed(reason.detail(localization)) }
    guard let failure = body.connectFailure else {
      if body.hasUnreadConnectFailure, let stateChangedAt = body.connectFailureStateChangedAt {
        return .failed(
          localization.string(.harnessAttentionConnectFailed), stateChangedAt: stateChangedAt)
      }
      return .failed(localization.string(.conversationStartCancelled))
    }
    let reason = failure.localizedMessage(localization.language)
    if case .repositoryUntrusted = failure {
      return .blocked(reason, stateChangedAt: body.connectFailureStateChangedAt)
    }
    return .failed(reason, stateChangedAt: body.connectFailureStateChangedAt)
  }
}
