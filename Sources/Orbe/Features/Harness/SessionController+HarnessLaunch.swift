import Foundation

extension SessionController {
  @discardableResult
  func launchHarnessTab(
    workspaceIndex: Int,
    cwd: String?,
    firstInput: String?,
    selection: NewTabSelection = .tab
  ) -> OpenedTab? {
    let conversationId = UUID()
    guard !isTerminatingHarness, workspaces.indices.contains(workspaceIndex),
      !store.containsHarnessConversation(conversationId)
    else { return nil }
    let ws = workspaces[workspaceIndex]
    let initialCwd = cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex)
    let (draft, inspection) = makeInitialDraft(for: ws, cwd: initialCwd)
    let tab = WorkspaceTab(
      id: tabIds.next(),
      harnessConversationId: conversationId,
      cwd: initialCwd,
      group: group(for: initialCwd, in: ws),
      binding: .fresh(draft: draft, environment: inspection.environment)
    )
    _ = wire(tab, in: ws)
    let opened = place(tab, workspaceIndex: workspaceIndex, selection: selection)
    let normalizedInput = firstInput.flatMap {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
    }
    if let normalizedInput, let body = tab.harnessBody {
      MainActor.assumeIsolated {
        startFreshHarnessConnect(
          body: body, tab: tab, workspace: ws, pendingFirstInput: .composer(normalizedInput),
          preinspected: inspection)
      }
    }
    return opened
  }

  @MainActor
  func openConversation(withDraft draft: String, inWorkspaceAt index: Int) -> Bool {
    guard
      let opened = launchHarnessTab(
        workspaceIndex: index, cwd: workspaces[index].rootPath, firstInput: nil),
      let tab = store.listedTab(id: opened.tabId), let body = tab.harnessBody
    else { return false }
    saveComposerDraft(draft, of: body)
    body.onChange?(.draftLoaded(draft))
    select(tab)
    return true
  }

  func makeInitialDraft(
    for workspace: Workspace?, cwd: String? = nil
  ) -> (HarnessDraftConfig, HarnessWorkspaceInspection) {
    let inspection = inspectHarnessWorkspace(workspace, cwd: cwd)
    return (inspection.makeInitialDraft(), inspection)
  }

  func inspectHarnessWorkspace(
    _ workspace: Workspace?,
    path: String? = nil, cwd: String? = nil
  ) -> HarnessWorkspaceInspection {
    MainActor.assumeIsolated {
      harnessInspector(for: workspace, path: path)(cwd)
    }
  }

  @MainActor
  func harnessInspector(for workspace: Workspace?, path: String?)
    -> @MainActor (String?) -> HarnessWorkspaceInspection
  {
    let settings = settingsStore.effective(override: workspace?.settingsOverride)
    let runtime = harnessRuntime
    let statuses = runtime.inspectAdapters(settings: settings, path: path)
    return { cwd in
      .make(
        settings: settings, runtime: runtime, adapterStatuses: statuses,
        workspaceId: workspace?.id, cwd: cwd ?? workspace?.rootPath)
    }
  }

  @MainActor
  func submitFreshFirstInput(_ input: HarnessHumanInput, for tab: WorkspaceTab) -> Bool {
    guard !isTerminatingHarness, let body = tab.harnessBody, !body.isClosed,
      !body.isConnecting, case .fresh = body.binding,
      let wsIndex = store.workspaceIndex(of: tab)
    else { return false }
    body.autoResendsFirstInput = true
    startFreshHarnessConnect(
      body: body, tab: tab, workspace: workspaces[wsIndex], pendingFirstInput: input)
    return body.isConnecting
  }

  @MainActor
  func startFreshHarnessConnect(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace,
    overrideDraft: HarnessDraftConfig? = nil,
    pendingFirstInput: HarnessHumanInput? = nil,
    preinspected: HarnessWorkspaceInspection? = nil
  ) {
    guard !body.isClosed, !harnessHubRegistry.isTerminating,
      var draft = overrideDraft ?? body.draftConfig
    else { return }
    let inspection = preinspected ?? inspectHarnessWorkspace(workspace, cwd: body.cwd)
    let environment = inspection.environment
    draft.fillUnresolvedKind(from: inspection.makeInitialDraft())
    draft.fixSelection()
    draft.applyImplicitApprovalPolicy(inspection.approvalPolicy)
    let target: HarnessConnectTarget
    switch inspection.resolveRootLaunch(for: draft) {
    case .launch(let kind, let model, _, _):
      target = HarnessConnectTarget(kind: kind, model: model)
    case .adapterError(let error):
      body.failFreshConnectImmediately(
        draft: draft, environment: environment, failure: .from(error),
        pendingFirstInput: pendingFirstInput)
      return
    case .allCandidatesUnavailable(let resolution):
      body.failFreshConnectImmediately(
        draft: draft, environment: environment,
        failure: .allFallbackCandidatesUnavailable(resolution),
        pendingFirstInput: pendingFirstInput)
      return
    }
    startHarnessConnect(
      mode: .fresh(draft: draft, target: target, environment: environment),
      body: body, tab: tab, workspace: workspace, pendingFirstInput: pendingFirstInput)
    if let tab, body.isConnecting, store.isHomeTab(tab) { advanceHomeTab() }
  }

  @MainActor
  func cancelFreshHarnessConnect(for tab: WorkspaceTab) {
    guard let body = tab.harnessBody, !body.isClosed, case .fresh = body.binding,
      body.isConnecting
    else { return }
    let inspection = inspectHarnessWorkspace(
      store.workspaceIndex(of: tab).map { workspaces[$0] }, cwd: tab.cwd)
    harnessHubRegistry.beginShutdown(conversationId: body.conversationId.uuidString)
    body.cancelFreshConnect(refreshedBy: inspection)
  }

  @MainActor
  func selectDraftModel(kind: HarnessAgentKind, model: String?, for tab: WorkspaceTab?) {
    guard let tab, let body = tab.harnessBody, body.draftConfig != nil else { return }
    let workspace = store.workspaceIndex(of: tab).map { workspaces[$0] }
    let policy = inspectHarnessWorkspace(workspace, cwd: tab.cwd).policy
    let limit = HarnessFallbackEvaluator.evaluate(kind: kind, model: model, policy: policy)
      .retryLimit
    body.updateFreshDraft(
      { $0.select(kind: kind, model: model, retryLimit: limit) }, clearFailure: true)
    try? harnessConfigStore.recordManualSelection(kind: kind, model: body.draftConfig?.model)
  }

  @MainActor
  func startHarnessResumeIfNeeded(
    saved: HarnessSavedConversation,
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    if isUsedByJobRun(body.conversationId) {
      body.awaitJob(saved)
      return
    }
    startHarnessConnect(
      mode: .resume(saved: saved, customConnector: harnessResumeConnector),
      body: body, tab: tab, workspace: workspace)
  }

  @MainActor
  func retryHarnessConnect(for tab: WorkspaceTab) {
    guard tab.activated, let body = tab.harnessBody, !body.isClosed, !isTerminatingHarness,
      !body.isConnecting, let index = store.workspaceIndex(of: tab)
    else { return }
    let workspace = workspaces[index]
    switch body.binding {
    case .saved(let saved, _):
      startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
    case .failed:
      loadAndBindConversation(body: body, tab: tab, workspace: workspace)
    case .fresh, .dormant, .awaitingJob, .live, .unavailable:
      break
    }
  }

  @MainActor
  func makeHarnessAdapterLauncher(for workspace: Workspace) -> HarnessAdapterLauncher {
    harnessRuntime.makeAdapterLauncher { [weak self, weak workspace] in
      guard let self else { return EffectiveSettings(SettingsLayer()) }
      return self.settingsStore.effective(override: workspace?.settingsOverride)
    }
  }

  func harnessTabSettings(for tab: WorkspaceTab) -> EffectiveSettings {
    let override = store.workspaceIndex(of: tab).flatMap { workspaces[$0].settingsOverride }
    return settingsStore.effective(override: override)
  }
}
