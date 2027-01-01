import Foundation

extension SessionController {
  @MainActor
  func openTabInBackground(for wait: ConversationWait) {
    let tab =
      store.tab(forHarnessConversationId: wait.conversation)
      ?? addDormantTab(for: wait.conversation, to: wait.job.workspace)?.tab
    guard let tab, !tab.activated, let index = store.workspaceIndex(of: tab) else { return }
    wakeHidden(tab, in: workspaces[index])
  }

  func addDormantTab(for conversation: UUID, to workspace: UUID) -> TabRef? {
    guard let index = workspaces.firstIndex(where: { $0.id == workspace }),
      let folder = folder(of: conversation)
    else { return nil }
    return restoreDormantHarnessTab(
      cwd: folder, conversationId: conversation, intoWorkspaceAt: index)
  }

  private func folder(of conversation: UUID) -> String? {
    MainActor.assumeIsolated {
      let id = conversation.uuidString
      return harnessHubRegistry.jobHub(for: id)?.cwd
        ?? harnessConversationStore.readOnlyCanonicalCwd(for: id)
    }
  }

  @MainActor
  func rebindConversation(_ conversation: UUID) {
    guard let tab = store.tab(forHarnessConversationId: conversation), let body = tab.harnessBody,
      !body.isDormant, let index = store.workspaceIndex(of: tab)
    else { return }
    loadAndBindConversation(body: body, tab: tab, workspace: workspaces[index])
  }
}

extension SessionController {
  @MainActor
  func conversationsReleased(usedByEndedRuns conversations: Set<UUID>) {
    for tab in store.allTabs().map(\.tab) {
      guard let body = tab.harnessBody, conversations.contains(body.conversationId),
        body.isAwaitingJob || body.isDormant, !isUsedByJobRun(body.conversationId),
        !isToBeKept(tab, body)
      else { continue }
      closeTab(tab, origin: .process)
    }
    resumeConversationsAwaitingJobs()
  }

  @MainActor
  func resumeConversationsAwaitingJobs() {
    for body in store.allTabs().compactMap(\.tab.harnessBody)
    where body.isAwaitingJob && !isUsedByJobRun(body.conversationId) {
      rebindConversation(body.conversationId)
    }
    notify(.chromeChanged)
  }

  @MainActor
  private func isToBeKept(_ tab: WorkspaceTab, _ body: HarnessTabBody) -> Bool {
    // 下書きを保存先へ渡させると、入力欄の変換中の文字が確定するので、選んでいるタブかを先に確かめる。
    tab === activeTab || losesUnsavedDocuments(tab) || hasUnsentText(tab, body)
  }

  @MainActor
  private func hasUnsentText(_ tab: WorkspaceTab, _ body: HarnessTabBody) -> Bool {
    guard queuedInstructions(of: tab).isEmpty else { return true }
    notify(.draftsFlushing([tab]))
    let scope = body.storageScope
    do {
      return try harnessConversationStore.loadComposerDraft(scope: scope) != nil
        || !harnessConversationStore.loadStash(scope: scope).isEmpty
    } catch { return true }
  }
}
