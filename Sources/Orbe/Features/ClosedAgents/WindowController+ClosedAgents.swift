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
    p.setItems(currentClosedAgentItems())
    model.closedAgentsPalette = p
    model.overlay = .closedAgentsPalette
    p.focus()
    reconfirmFocusNextTick()
  }

  func refreshClosedAgentsPalette() {
    guard model.overlay == .closedAgentsPalette else { return }
    model.closedAgentsPalette?.setItems(currentClosedAgentItems())
  }

  func currentClosedAgentItems() -> [ClosedAgentItem] {
    let closedConversations: [HarnessConversationSummary] = MainActor.assumeIsolated {
      do {
        return try harnessConversationStore.listConversations(restorableOnly: true)
      } catch {
        NSLog("%@", "[harness] failed to list closed conversations: \(error)")
        return []
      }
    }
    return ClosedAgentsSnapshot.items(
      events: sessionLog.events,
      present: store.presentSessionIds,
      closedConversations: closedConversations,
      openConversationIds: store.openHarnessConversationIds,
      workspaceId: current.id,
      rootPath: current.rootPath)
  }

  private func restoreClosedAgent(_ item: ClosedAgentItem) {
    switch item.kind {
    case .terminal(let sessionId, let command):
      if let existing = store.allTabs().first(where: {
        $0.tab.terminalBody?.agentSlot.session?.sessionId == sessionId
      })?.tab {
        _ = controlFocusTab(tabId: existing.id)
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
        _ = controlFocusTab(tabId: existing.id)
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
