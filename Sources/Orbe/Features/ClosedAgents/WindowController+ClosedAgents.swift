import AppKit

extension WindowController {
  func showClosedAgentsPalette() {
    if model.overlay == .closedAgentsPalette {
      model.closedAgentsPalette?.focus()
      return
    }
    let p = ClosedAgentsPaletteModel(localization: localization)
    p.onDismiss = { [weak self] in self?.dismissPalette() }
    p.onRestore = { [weak self] item in self?.restoreClosedAgent(item) }
    p.setItems(session.closedAgentItems())
    model.closedAgentsPalette = p
    model.overlay = .closedAgentsPalette
    p.focus()
    reconfirmFocusNextTick()
    session.refreshClosedAgentRecords()
  }

  func refreshClosedAgentsPalette() {
    guard model.overlay == .closedAgentsPalette else { return }
    model.closedAgentsPalette?.setItems(session.closedAgentItems())
  }

  private func restoreClosedAgent(_ item: ClosedAgentItem) {
    switch item.kind {
    case .terminal(let sessionId, let command):
      if let existing = store.allTabs().first(where: {
        $0.tab.terminalBody?.agentSlot.session?.sessionId == sessionId
      })?.tab {
        session.select(existing)
        dismissPalette()
        return
      }
      guard !isTerminatingHarness,
        let restored = session.restoreDormantTab(
          TabState(
            cwd: item.cwd,
            agent: AgentSession(command: command, sessionId: sessionId),
            explicitTitle: nil),
          intoWorkspaceAt: activeWorkspace)
      else {
        dismissPalette()
        return
      }
      session.select(.tab(restored.tab))
      dismissPalette()
    case .harness(let conversationId, _):
      if let existing = store.tab(forHarnessConversationId: conversationId) {
        session.select(existing)
        dismissPalette()
        return
      }
      guard !isTerminatingHarness,
        let restored = session.restoreDormantHarnessTab(
          cwd: item.cwd,
          conversationId: conversationId,
          explicitTitle: nil,
          intoWorkspaceAt: activeWorkspace)
      else {
        dismissPalette()
        return
      }
      session.select(.tab(restored.tab))
      dismissPalette()
    }
  }
}
