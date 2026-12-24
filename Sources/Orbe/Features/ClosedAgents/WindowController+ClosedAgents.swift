import AppKit

/// ⇧⌘T「閉じたエージェント」パレットの提示・追従・復元。
extension WindowController {
  /// ⇧⌘T。アクティブ workspace で閉じたまま戻っていないエージェントの一覧を開く（既に開いていれば
  /// 再フォーカス）。閉じ側は Esc / scrim（`dismissPalette`）。0 タブでも開く（`availableWithoutTabs`）。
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

  /// `flushChrome` から呼ぶ追従（既存 coalesce に相乗り）。表示中だけ一覧を組み直す。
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

  /// 選んだ 1 件を休眠チケットとしてアクティブ workspace に足し（同じ worktree の連の右端、無ければ末尾）、
  /// パレットを閉じてそのタブを選択して起こす。既に開いている同一性・会話は二重起動せず既存タブへ移る。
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
        let restored = restoreDormantTab(
          TabState(
            cwd: item.cwd,
            agent: AgentSession(command: command, sessionId: sessionId),
            explicitTitle: nil),
          intoWorkspaceAt: activeWorkspace)
      else {
        dismissPalette()
        return
      }
      select(.tab(restored.tab))
      dismissPalette()
    case .harness(let conversationId, _):
      if let existing = store.tab(forHarnessConversationId: conversationId) {
        _ = controlFocusTab(tabId: existing.id)
        dismissPalette()
        return
      }
      guard !isTerminatingHarness,
        let restored = restoreDormantHarnessTab(
          cwd: item.cwd,
          conversationId: conversationId,
          explicitTitle: nil,
          intoWorkspaceAt: activeWorkspace)
      else {
        dismissPalette()
        return
      }
      select(.tab(restored.tab))
      dismissPalette()
    }
  }
}
