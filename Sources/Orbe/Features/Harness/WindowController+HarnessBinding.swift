import Foundation

extension WindowController {
  @MainActor
  func loadAndBindConversation(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    guard !body.isClosed, !isTerminatingHarness else { return }
    let id = body.conversationId.uuidString
    showingLoadFailure(in: body) {
      if let hub = harnessHubRegistry.jobHub(for: id) {
        do { try loadDormantDraftData(body) } catch HarnessStoreError.databaseUnavailable {}
        body.attachHub(hub)
        return
      }
      do {
        let saved = try harnessConversationStore.loadConversation(id: id)
        try loadDormantDraftData(body)
        body.applySavedConversation(saved)
        startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
      } catch HarnessStoreError.conversationNotFound {
        try loadDormantDraftData(body)
        bindEmptyConversation(body: body, tab: tab, workspace: workspace)
      }
    }
  }

  @MainActor
  func loadDormantDraftData(_ body: HarnessTabBody) throws {
    guard body.isDormant else { return }
    let stash = try harnessConversationStore.loadStash(scope: body.storageScope)
    let draft = try harnessConversationStore.loadComposerDraft(scope: body.storageScope)
    body.stash.load(stash)
    if let draft { body.hostView.streamModel?.composer.loadPersistedDraft(draft) }
  }

  @MainActor
  private func showingLoadFailure(in body: HarnessTabBody, _ load: () throws -> Void) {
    do { try load() } catch HarnessStoreError.corruptConversation {
      body.binding = .unavailable(.corruptConversation)
    } catch HarnessStoreError.databaseUnavailable(let reason) {
      body.binding = .unavailable(.databaseUnavailable(reason))
    } catch {
      body.binding = .unavailable(.loadFailed(error.localizedDescription))
    }
  }

  @MainActor
  func bindEmptyConversation(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    let resolvedWorkspace =
      workspace ?? tab.flatMap { t in store.workspaceIndex(of: t).map { workspaces[$0] } }
    let (draft, inspection) = makeInitialDraft(for: resolvedWorkspace)
    body.applyFreshDraft(draft, environment: inspection.environment)
  }
}
