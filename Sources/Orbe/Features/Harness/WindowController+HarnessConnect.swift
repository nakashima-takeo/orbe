import Foundation

/// 新規・再開の非同期接続の単一骨格と、接続確立・失敗の確定。
extension WindowController {
  enum HarnessConnectMode {
    /// 初回接続。接続前の同期診断で確定した構成・CLI・環境を持つ。
    case fresh(
      draft: HarnessDraftConfig, kind: HarnessAgentKind, environment: HarnessDraftEnvironment)
    case resume(saved: HarnessSavedConversation, customConnector: HarnessResumeConnector?)

    var initialBinding: HarnessTabBinding {
      switch self {
      case .fresh(let draft, _, let environment): .fresh(draft: draft, environment: environment)
      case .resume(let saved, _): .saved(saved, failure: nil)
      }
    }
  }

  private enum HarnessConnectPlan {
    case skip
    case fresh(HarnessHubOptions)
    case resume(HarnessSavedConversation, HarnessHubResumeOptions)
  }

  /// 新規・再開の非同期接続を単一骨格で実行する。開始・確立・失敗はそれぞれ 1 回の `.bodyChanged` で確定する。
  /// `WindowController.deinit` 解放を妨げないよう、`await` を跨いで `self` を強参照保持せず
  /// `[weak self]` と `static` 待機関数に分離する。
  @MainActor
  func startHarnessConnect(
    mode: HarnessConnectMode,
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?,
    pendingFirstInput: String? = nil
  ) {
    guard !body.isClosed, !harnessHubRegistry.isTerminating else { return }
    let registry = harnessHubRegistry
    let conversationId = body.conversationId.uuidString
    body.beginConnectTask(
      initialBinding: mode.initialBinding,
      pendingFirstInput: pendingFirstInput
    ) { token in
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
          guard attached else {
            registry.beginShutdown(hub: hub)
            if Self.shouldRecordConnectFailure(
              for: tab?.harnessBody, token: token, registry: registry)
            {
              throw HarnessHubError.hubClosed
            }
            return
          }
        } catch {
          guard
            Self.shouldRecordConnectFailure(
              for: tab?.harnessBody, token: token, registry: registry),
            let failedBody = tab?.harnessBody
          else { return }
          self?.recordHarnessConnectFailure(
            error, mode: mode, body: failedBody, workspace: workspace, token: token)
        }
      }
    }
  }

  /// 非同期接続の失敗を確定する。初回接続は最新の設定・環境を引き取ったうえで失敗を裁定し、
  /// 未送信の初回入力を入力欄へ戻す。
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
      let inspection = inspectHarnessWorkspace(
        settings: settingsStore.effective(override: workspace.settingsOverride))
      let nextFailure = inspection.refreshFreshDraft(&draft, failure: failure)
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
    case .fresh(let draft, let kind, _):
      let settings = settingsStore.effective(override: workspace.settingsOverride)
      let options = HarnessHubOptions(
        conversationId: body.conversationId.uuidString,
        cwd: body.cwd,
        workspaceId: workspace.id,
        workspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath,
        kind: kind,
        model: draft.explicitModel,
        defaultModels: settings.harnessDefaultModels,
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
}
