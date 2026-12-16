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
    let initialCwd = cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex)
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
    let opened = place(
      tab, workspaceIndex: workspaceIndex, selection: selects ? .tab : .unselected)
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
    startHarnessConnect(
      mode: .fresh(conversationId: body.conversationId.uuidString),
      body: body, tab: tab, workspace: workspace)
  }

  @MainActor
  func startHarnessResumeIfNeeded(
    saved: HarnessSavedConversation,
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    startHarnessConnect(
      mode: .resume(saved: saved, customConnector: harnessResumeConnector),
      body: body, tab: tab, workspace: workspace)
  }

  private enum HarnessConnectMode {
    case fresh(conversationId: String)
    case resume(saved: HarnessSavedConversation, customConnector: HarnessResumeConnector?)

    var conversationId: String {
      switch self {
      case .fresh(let conversationId): conversationId
      case .resume(let saved, _): saved.id
      }
    }

    var initialBinding: HarnessTabBinding {
      switch self {
      case .fresh: .fresh()
      case .resume(let saved, _): .saved(saved, failure: nil)
      }
    }

    func failureBinding(_ failure: HarnessConnectFailure) -> HarnessTabBinding {
      switch self {
      case .fresh: .fresh(failure: failure)
      case .resume(let saved, _): .saved(saved, failure: failure)
      }
    }
  }

  private enum HarnessConnectPlan {
    case skip
    case fresh(HarnessHubOptions)
    case resume(HarnessSavedConversation, HarnessHubResumeOptions)
  }

  /// 新規・再開の非同期接続を単一骨格で実行する。
  /// `WindowController.deinit` 解放を妨げないよう、`await` を跨いで `self` を強参照保持せず
  /// `[weak self]` と `static` 待機関数に分離する。
  @MainActor
  private func startHarnessConnect(
    mode: HarnessConnectMode,
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    guard !body.isClosed, !harnessHubRegistry.isTerminating else { return }
    body.binding = mode.initialBinding
    let registry = harnessHubRegistry
    let conversationId = mode.conversationId
    body.beginConnectTask { token in
      Task { @MainActor [weak self, weak tab, weak workspace] in
        defer { tab?.harnessBody?.finishConnectTask(token: token) }
        guard self?.canContinueHarnessConnect(tab: tab, workspace: workspace, token: token) == true
        else { return }
        do {
          let hub: HarnessHub
          if case .resume(let saved, let customConnector?) = mode {
            guard let startTab = tab, let startWorkspace = workspace else { return }
            hub = try await customConnector(saved, startTab, startWorkspace, registry)
          } else {
            try await Self.waitForStoppingBeforeConnect(
              conversationId: conversationId, registry: registry)
            let plan =
              try self?.prepareHarnessConnectPlan(
                mode: mode, tab: tab, workspace: workspace, token: token) ?? .skip
            switch plan {
            case .skip:
              return
            case .fresh(let options):
              hub = try await registry.openNew(options)
            case .resume(let saved, let options):
              hub = try await registry.openResumed(saved: saved, options: options)
            }
          }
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
            tab?.harnessBody?.binding = mode.failureBinding(.from(error))
          }
        }
      }
    }
  }

  @MainActor
  private func prepareHarnessConnectPlan(
    mode: HarnessConnectMode,
    tab: WorkspaceTab?,
    workspace: Workspace?,
    token: UInt64
  ) throws -> HarnessConnectPlan {
    guard canContinueHarnessConnect(tab: tab, workspace: workspace, token: token),
      let body = tab?.harnessBody, let workspace
    else { return .skip }
    switch mode {
    case .fresh(let conversationId):
      let settings = settingsStore.effective(override: workspace.settingsOverride)
      let kind = try harnessAdapterResolver.resolveDefaultKind(settings: settings).get()
      let approvalPolicy = settings[SettingKeys.harnessApprovalPolicy]
      let options = HarnessHubOptions(
        conversationId: conversationId,
        cwd: body.cwd,
        workspaceId: workspace.id,
        workspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath,
        kind: kind,
        defaultModels: settings.harnessDefaultModels,
        approvalPolicy: approvalPolicy,
        adapterLauncher: makeHarnessAdapterLauncher(for: workspace)
      )
      return .fresh(options)
    case .resume(let saved, _):
      return .resume(saved, makeResumeHarnessOptions(for: workspace))
    }
  }

  @MainActor
  private func canContinueHarnessConnect(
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
  private func canAttachHarnessHub(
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
  private static func shouldRecordConnectFailure(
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
  private func makeResumeHarnessOptions(for workspace: Workspace) -> HarnessHubResumeOptions {
    let settings = settingsStore.effective(override: workspace.settingsOverride)
    return HarnessHubResumeOptions(
      defaultModels: settings.harnessDefaultModels,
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
