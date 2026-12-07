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
    let tab = WorkspaceTab(
      harnessConversationId: conversationId,
      cwd: initialCwd,
      group: tabGroup,
      translucency: chromeTranslucency,
      binding: .fresh()
    )
    tab.harnessBody?.setPendingFirstInput(firstInput)
    _ = wire(tab)
    let opened = place(tab, workspaceIndex: workspaceIndex, selects: selects)
    if let body = tab.harnessBody {
      MainActor.assumeIsolated {
        startNewHarnessIfNeeded(body: body, tab: tab, workspace: ws)
      }
    }
    return opened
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
        guard self?.canContinueHarnessConnect(tab: tab, workspace: workspace, token: token) == true
        else { return }
        do {
          try await Self.waitForStoppingBeforeConnect(
            conversationId: conversationId, registry: registry)
          let options: HarnessHubOptions? = try {
            guard let self else { return nil }
            return try self.makeNewHarnessOptions(
              conversationId: conversationId, tab: tab, workspace: workspace, token: token)
          }()
          guard let options else { return }
          let hub = try await Self.executeNewHarnessConnect(options: options, registry: registry)
          let shouldAttach =
            self?.canAttachHarnessHub(
              hub, conversationId: conversationId, tab: tab, token: token) == true
          guard shouldAttach, let attachedBody = tab?.harnessBody else {
            registry.beginShutdown(hub: hub)
            return
          }
          attachedBody.attachHub(hub)
        } catch {
          if Self.shouldRecordConnectFailure(
            for: tab?.harnessBody, token: token, registry: registry)
          {
            tab?.harnessBody?.binding = .fresh(failure: .from(error))
          }
        }
      }
    }
  }

  @MainActor
  func canContinueHarnessConnect(
    tab: WorkspaceTab?,
    workspace: Workspace?,
    token: UInt64
  ) -> Bool {
    guard let tab, workspace != nil, let body = tab.harnessBody,
      !Task.isCancelled, !body.isClosed, !harnessHubRegistry.isTerminating,
      body.isCurrentConnectTask(token: token)
    else { return false }
    return store.workspaceIndex(of: tab) != nil
  }

  @MainActor
  func canAttachHarnessHub(
    _ hub: HarnessHub,
    conversationId: String,
    tab: WorkspaceTab?,
    token: UInt64
  ) -> Bool {
    guard let tab, let body = tab.harnessBody,
      !Task.isCancelled, !body.isClosed, !harnessHubRegistry.isTerminating,
      body.isCurrentConnectTask(token: token),
      store.workspaceIndex(of: tab) != nil,
      hub.conversationId == conversationId
    else { return false }
    return harnessHubRegistry.activeHub(for: hub.conversationId) === hub
  }

  @MainActor
  static func shouldRecordConnectFailure(
    for body: HarnessTabBody?,
    token: UInt64,
    registry: HarnessHubRegistry
  ) -> Bool {
    guard let body, !Task.isCancelled, !body.isClosed, !registry.isTerminating else {
      return false
    }
    return body.isCurrentConnectTask(token: token)
  }

  @MainActor
  private func makeNewHarnessOptions(
    conversationId: String,
    tab: WorkspaceTab?,
    workspace: Workspace?,
    token: UInt64
  ) throws -> HarnessHubOptions? {
    guard canContinueHarnessConnect(tab: tab, workspace: workspace, token: token),
      let body = tab?.harnessBody, let workspace
    else { return nil }
    let settings = settingsStore.effective(override: workspace.settingsOverride)
    let kind = try harnessAdapterResolver.resolveDefaultKind(settings: settings).get()
    return HarnessHubOptions(
      conversationId: conversationId,
      cwd: body.cwd,
      workspaceId: workspace.id,
      workspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath,
      kind: kind,
      adapterLauncher: makeHarnessAdapterLauncher(for: workspace)
    )
  }

  @MainActor
  func makeResumeHarnessOptions(for workspace: Workspace) -> HarnessHubResumeOptions {
    HarnessHubResumeOptions(
      adapterLauncher: makeHarnessAdapterLauncher(for: workspace),
      contextWorkspaceId: workspace.id,
      contextWorkspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath
    )
  }

  @MainActor
  private static func waitForStoppingBeforeConnect(
    conversationId: String,
    registry: HarnessHubRegistry
  ) async throws {
    try await registry.waitForStoppingIfNeeded(conversationId: conversationId)
    try Task.checkCancellation()
    guard !registry.isTerminating else { throw HarnessHubError.registryShuttingDown }
  }

  @MainActor
  private static func executeNewHarnessConnect(
    options: HarnessHubOptions,
    registry: HarnessHubRegistry
  ) async throws -> HarnessHub {
    try await registry.openNew(options)
  }

  @MainActor
  static func defaultResumeHarness(
    saved: HarnessSavedConversation,
    options: HarnessHubResumeOptions,
    registry: HarnessHubRegistry
  ) async throws -> HarnessHub {
    try await waitForStoppingBeforeConnect(conversationId: saved.id, registry: registry)
    return try await registry.openResumed(saved: saved, options: options)
  }

  @MainActor
  func retryHarnessConnect(for tab: WorkspaceTab) {
    guard tab.activated, let body = tab.harnessBody, !body.isClosed, !isTerminatingHarness,
      !body.isConnecting, let index = store.workspaceIndex(of: tab)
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
