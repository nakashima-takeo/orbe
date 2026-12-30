import Foundation

extension WindowController {
  func connectConversation(of tab: WorkspaceTab, in workspace: Workspace?) {
    guard let body = tab.harnessBody else { return }
    MainActor.assumeIsolated {
      guard body.storageScope == .home else {
        loadAndBindConversation(body: body, tab: tab, workspace: workspace)
        return
      }
      guard !isTerminatingHarness else { return }
      loadHomeDraftDataIfAvailable(body, tab: tab)
      bindEmptyConversation(body: body, tab: nil, workspace: workspace)
    }
  }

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
        do {
          try restoreDraftDataIfNeeded(body, tab: tab)
        } catch {
          if harnessConversationStore.isAvailable { throw error }
        }
        body.attachHub(hub)
        return
      }
      do {
        let saved = try harnessConversationStore.loadConversation(id: id)
        try restoreDraftDataIfNeeded(body, tab: tab)
        body.applySavedConversation(saved)
        startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
      } catch HarnessStoreError.conversationNotFound {
        try restoreDraftDataIfNeeded(body, tab: tab)
        bindEmptyConversation(body: body, tab: tab, workspace: workspace)
      }
    }
  }

  @MainActor
  private func restoreDraftDataIfNeeded(_ body: HarnessTabBody, tab: WorkspaceTab?) throws {
    let pending = body.pendingDraftRestoration
    guard !pending.isEmpty else { return }
    let stash = try harnessConversationStore.loadStash(scope: body.storageScope)
    let draft = try harnessConversationStore.loadComposerDraft(scope: body.storageScope)
    if pending.contains(.stash) {
      body.stash.load(stash)
      body.pendingDraftRestoration.remove(.stash)
    }
    if pending.contains(.composer),
      let composer = tab.flatMap(harnessHost(of:))?.streamModel?.composer
    {
      if let draft { composer.loadPersistedDraft(draft) }
      body.pendingDraftRestoration.remove(.composer)
    }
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
