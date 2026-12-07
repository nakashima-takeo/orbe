import Foundation

/// ハーネスタブの新規起動・`firstInput` 引き渡し・既定再開接続・再試行・アダプタ launcher 結線。
extension WindowController {
  @discardableResult
  func launchHarnessTab(
    workspaceIndex: Int,
    cwd: String?,
    firstInput: String?,
    selects: Bool = true
  ) -> OpenedTab? {
    let conversationId = UUID()
    guard !isTerminatingHarness, workspaces.indices.contains(workspaceIndex),
      !store.containsHarnessConversation(conversationId)
    else { return nil }
    let ws = workspaces[workspaceIndex]
    let initialCwd = cwd ?? store.newTabCwd(inWorkspaceAt: workspaceIndex)
    let tabGroup = group(for: initialCwd, in: ws)
    weak var weakTab: WorkspaceTab?
    let tab = WorkspaceTab(
      harnessConversationId: conversationId,
      cwd: initialCwd,
      group: tabGroup,
      translucency: chromeTranslucency,
      binding: .fresh(),
      rebind: { [weak self, weak ws] body in
        self?.startNewHarnessIfNeeded(body: body, tab: weakTab, workspace: ws)
      }
    )
    weakTab = tab
    tab.harnessBody?.setPendingFirstInput(firstInput)
    _ = wire(tab)
    return place(tab, workspaceIndex: workspaceIndex, selects: selects)
  }

  @MainActor
  func startNewHarnessIfNeeded(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    guard !body.isClosed, !harnessHubRegistry.isTerminating else { return }
    body.binding = .fresh()
    let registry = harnessHubRegistry
    let conversationId = body.conversationId.uuidString
    body.beginConnectTask { token in
      Task { @MainActor [weak self, weak tab, weak workspace] in
        defer { tab?.harnessBody?.finishConnectTask(token: token) }
        guard let self, let startTab = tab, let startWorkspace = workspace,
          let currentBody = startTab.harnessBody, !Task.isCancelled, !currentBody.isClosed,
          !registry.isTerminating, self.store.workspaceIndex(of: startTab) != nil
        else { return }
        await self.executeNewHarnessConnect(
          conversationId: conversationId,
          body: currentBody,
          tab: startTab,
          workspace: startWorkspace,
          registry: registry
        )
      }
    }
  }

  @MainActor
  private func executeNewHarnessConnect(
    conversationId: String,
    body: HarnessTabBody,
    tab: WorkspaceTab,
    workspace: Workspace,
    registry: HarnessHubRegistry
  ) async {
    do {
      try await registry.waitForStoppingIfNeeded(conversationId: conversationId)
      guard !Task.isCancelled, !body.isClosed, !registry.isTerminating,
        store.workspaceIndex(of: tab) != nil
      else { return }
      let settings = settingsStore.effective(override: workspace.settingsOverride)
      let kind = try harnessAdapterResolver.resolveDefaultKind(settings: settings).get()
      let options = HarnessHubOptions(
        conversationId: conversationId,
        cwd: body.cwd,
        workspaceId: workspace.id,
        workspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath,
        kind: kind,
        adapterLauncher: makeHarnessAdapterLauncher(for: workspace)
      )
      let hub = try await registry.openNew(options)
      guard !Task.isCancelled, !body.isClosed, !registry.isTerminating,
        store.workspaceIndex(of: tab) != nil,
        hub.conversationId == conversationId,
        registry.activeHub(for: hub.conversationId) === hub
      else {
        registry.beginShutdown(hub: hub)
        return
      }
      body.attachHub(hub)
    } catch {
      if !Task.isCancelled, !body.isClosed {
        body.binding = .fresh(failure: .from(error))
      }
    }
  }

  @MainActor
  func defaultResumeHarness(
    saved: HarnessSavedConversation,
    workspace: Workspace,
    registry: HarnessHubRegistry
  ) async throws -> HarnessHub {
    try await registry.waitForStoppingIfNeeded(conversationId: saved.id)
    try Task.checkCancellation()
    guard !registry.isTerminating else { throw HarnessHubError.registryShuttingDown }
    let options = HarnessHubResumeOptions(
      adapterLauncher: makeHarnessAdapterLauncher(for: workspace),
      contextWorkspaceId: workspace.id,
      contextWorkspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath
    )
    return try await registry.openResumed(saved: saved, options: options)
  }

  @MainActor
  func retryHarnessConnect(for tab: WorkspaceTab) {
    guard let body = tab.harnessBody, !body.isClosed, !isTerminatingHarness, !body.isConnecting,
      let index = store.workspaceIndex(of: tab)
    else { return }
    let workspace = workspaces[index]
    switch body.binding {
    case .fresh:
      startNewHarnessIfNeeded(body: body, tab: tab, workspace: workspace)
    case .saved(let saved, _):
      startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
    case .failed:
      loadAndBindConversation(body: body, tab: tab, workspace: workspace)
    case .dormant, .live, .unavailable:
      break
    }
  }

  func makeHarnessAdapterLauncher(for workspace: Workspace) -> HarnessAdapterLauncher {
    harnessRuntime.adapterResolver.makeLauncher { [weak self, weak workspace] in
      guard let self else { return EffectiveSettings(SettingsLayer()) }
      return self.settingsStore.effective(override: workspace?.settingsOverride)
    }
  }
}
