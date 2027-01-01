import Foundation

extension SessionController {
  enum HarnessConnectMode {
    case fresh(
      draft: HarnessDraftConfig, target: HarnessConnectTarget, environment: HarnessDraftEnvironment)
    case resume(saved: HarnessSavedConversation, customConnector: HarnessResumeConnector?)

    var initialBinding: HarnessTabBinding {
      switch self {
      case .fresh(let draft, _, let environment): .fresh(draft: draft, environment: environment)
      case .resume(let saved, _): .saved(saved, failure: nil)
      }
    }

    var connectingTarget: HarnessConnectTarget? {
      if case .fresh(_, let target, _) = self { return target }
      return nil
    }
  }

  private enum HarnessConnectPlan {
    case skip
    case fresh(HarnessHubOptions)
    case resume(HarnessSavedConversation, HarnessHubResumeOptions)
  }

  @MainActor
  func startHarnessConnect(
    mode: HarnessConnectMode,
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?,
    pendingFirstInput: HarnessHumanInput? = nil
  ) {
    guard !body.isClosed, !harnessHubRegistry.isTerminating else { return }
    if let target = untrustedTarget(of: mode, body: body) {
      failUntrustedConnect(
        target, mode: mode, body: body, pendingFirstInput: pendingFirstInput)
      return
    }
    let registry = harnessHubRegistry
    let conversationId = body.conversationId.uuidString
    body.beginConnectTask(
      initialBinding: mode.initialBinding,
      connectingTarget: mode.connectingTarget,
      pendingFirstInput: pendingFirstInput
    ) { token in
      Task { @MainActor [weak self, weak tab, weak workspace] in
        defer { tab?.harnessBody?.finishConnectTask(token: token) }
        while self?.canContinueHarnessConnect(tab: tab, workspace: workspace, token: token) == true
        {
          do {
            let hub: HarnessHub
            if case .resume(let saved, let customConnector?) = mode {
              guard let startTab = tab, let startWorkspace = workspace else { return }
              hub = try await customConnector(saved, startTab, startWorkspace, registry)
            } else {
              try await Self.waitForStoppingBeforeConnect(
                conversationId: conversationId, registry: registry)
              let plan =
                self?.prepareHarnessConnectPlan(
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
            let attached =
              self?.canAttachHarnessHub(
                hub, conversationId: conversationId, tab: tab, token: token) == true
              && tab?.harnessBody?.completeConnectTask(token: token, attaching: hub) == true
            guard !attached else { return }
            registry.beginShutdown(hub: hub)
            throw HarnessHubError.hubClosed
          } catch {
            guard
              Self.shouldRecordConnectFailure(
                for: tab?.harnessBody, token: token, registry: registry),
              let failedBody = tab?.harnessBody
            else { return }
            if self?.isAdapterFailureResolved(error, mode: mode, workspace: workspace) == true {
              continue
            }
            self?.recordHarnessConnectFailure(
              error, mode: mode, body: failedBody, workspace: workspace, token: token)
            return
          }
        }
      }
    }
  }

  @MainActor
  private func untrustedTarget(
    of mode: HarnessConnectMode, body: HarnessTabBody
  ) -> HarnessRepositoryTarget? {
    let folder =
      switch mode {
      case .fresh: body.cwd
      case .resume(let saved, _): saved.cwd
      }
    let config = harnessConfigStore.snapshot()
    let blocker = HarnessSession.launchBlocker(in: folder) { config.trustBasis(of: $0) != nil }
    guard case .repositoryUntrusted(let target)? = blocker else { return nil }
    return target
  }

  @MainActor
  private func failUntrustedConnect(
    _ target: HarnessRepositoryTarget,
    mode: HarnessConnectMode,
    body: HarnessTabBody,
    pendingFirstInput: HarnessHumanInput?
  ) {
    switch mode {
    case .fresh(let draft, _, let environment):
      body.failFreshConnectImmediately(
        draft: draft, environment: environment, failure: .repositoryUntrusted(target),
        pendingFirstInput: pendingFirstInput)
    case .resume(let saved, _):
      body.failSavedConnectImmediately(saved, failure: .repositoryUntrusted(target))
    }
  }

  @MainActor
  private func isAdapterFailureResolved(
    _ error: Error, mode: HarnessConnectMode, workspace: Workspace?
  ) -> Bool {
    let failure = HarnessConnectFailure.from(error)
    guard failure.adapterError != nil, let workspace else { return false }
    let requiredKind: HarnessAgentKind?
    switch mode {
    case .fresh(_, let target, _): requiredKind = target.kind
    case .resume(let saved, _): requiredKind = Self.requiredAdapterKind(of: saved, failure: failure)
    }
    guard let requiredKind else { return false }
    return inspectHarnessWorkspace(workspace).environment.adapterStatuses[requiredKind]?
      .isAvailable == true
  }

  @MainActor
  private func recordHarnessConnectFailure(
    _ error: Error,
    mode: HarnessConnectMode,
    body: HarnessTabBody,
    workspace: Workspace?,
    token: UInt64
  ) {
    switch mode {
    case .resume(let saved, _):
      body.failConnectTask(
        token: token, binding: .saved(saved, failure: .from(error)),
        recoverUnsentFirstInput: false)
    case .fresh(let connectedDraft, _, let connectedEnvironment):
      var draft = body.draftConfig ?? connectedDraft
      let failure = HarnessConnectFailure.from(error)
      guard let workspace else {
        body.failConnectTask(
          token: token,
          binding: .fresh(draft: draft, environment: connectedEnvironment, failure: failure),
          recoverUnsentFirstInput: true)
        return
      }
      let inspection = inspectHarnessWorkspace(workspace, cwd: body.cwd)
      let nextFailure = inspection.refreshFreshDraft(
        &draft, failure: failure, availabilityChanged: false)
      body.failConnectTask(
        token: token,
        binding: .fresh(draft: draft, environment: inspection.environment, failure: nextFailure),
        recoverUnsentFirstInput: true)
    }
  }

  @MainActor
  private func prepareHarnessConnectPlan(
    mode: HarnessConnectMode,
    tab: WorkspaceTab?,
    workspace: Workspace?,
    token: UInt64
  ) -> HarnessConnectPlan {
    guard canContinueHarnessConnect(tab: tab, workspace: workspace, token: token),
      let body = tab?.harnessBody, let workspace
    else { return .skip }
    switch mode {
    case .fresh(let draft, let target, _):
      let options = HarnessHubOptions(
        conversationId: body.conversationId.uuidString,
        cwd: body.cwd,
        workspaceId: workspace.id,
        workspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath,
        kind: target.kind,
        model: target.model,
        effort: draft.effort,
        approvalPolicy: draft.approvalPolicy,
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
}
