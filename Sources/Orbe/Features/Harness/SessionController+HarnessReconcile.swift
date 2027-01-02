import Foundation

extension SessionController {
  func reflectInHarness(
    _ change: SettingChange, scope: SettingsScope, target: Workspace,
    previousGlobal: SettingsLayer, previousOverride: SettingsLayer?
  ) {
    let affectedWorkspaces: Set<UUID>? =
      HarnessSettingsOrAdapterChangeTrigger.adapterCommandKind(for: change.id).map { kind in
        guard scope == .global else { return [target.id] }
        let key = SettingKeys.harnessAdapterCommand(for: kind)
        return Set(workspaces.filter { $0.settingsOverride?[key] == nil }.map(\.id))
      }
    guard
      let trigger = HarnessSettingsOrAdapterChangeTrigger.from(
        settingID: change.id, scope: scope, workspaceId: target.id,
        affectedWorkspaces: affectedWorkspaces)
    else { return }
    MainActor.assumeIsolated {
      harnessRuntime.performBatchedFallbackPolicyChanges {
        if case .adapterCommandChanged(let kind, let affectedWorkspaces) = trigger {
          let key = SettingKeys.harnessAdapterCommand(for: kind)
          let previous =
            scope == .global
            ? previousGlobal[key]
            : previousOverride?[key] ?? previousGlobal[key]
          let invalidationScope: HarnessAdapterInvalidationScope
          if scope == .global {
            let retained = Set(
              previous.map { prev in
                workspaces.filter { $0.settingsOverride?[key] == prev }.map(\.id)
              } ?? [])
            invalidationScope = .globalCommand(
              affectedWorkspaces: affectedWorkspaces,
              retainedWorkspaces: retained,
              affectsFront: affectedWorkspaces.contains(current.id),
              commands: .matching(previous))
          } else {
            invalidationScope = .workspace(
              target.id, affectsFront: target === current, commands: .matching(previous))
          }
          harnessRuntime.invalidateAdapterConfiguration(for: kind, scope: invalidationScope)
        }
        reconcileHarnessTabsAfterChange(trigger)
        if case .adapterCommandChanged(let kind, let affectedWorkspaces) = trigger {
          let targetHubIds = harnessRuntime.hubRegistry.activeHubIds(
            inWorkspaces: affectedWorkspaces)
          harnessRuntime.notifyFallbackPolicyChanged(
            .adapterConfiguration([kind]), targetHubIds: targetHubIds)
        }
      }
    }
  }

  @MainActor
  @discardableResult
  func reconcileHarnessTabsAfterChange(
    _ trigger: HarnessSettingsOrAdapterChangeTrigger
  ) -> Set<HarnessAgentKind> {
    guard !isTerminatingHarness else { return [] }
    var retriedKinds: Set<HarnessAgentKind> = []
    if case .fallbackSettingsChanged = trigger {
      harnessRuntime.notifyFallbackSettingsChanged()
    } else if trigger.reinspectAdapters {
      let inspections = inspectHarnessWorkspaces(for: trigger)
      var handledTabIds: Set<ObjectIdentifier> = []
      retriedKinds = autoRetryHarnessCandidates(
        trigger, inspections: inspections, handledTabIds: &handledTabIds)
      refreshFreshHarnessTabs(inspections: inspections, excluding: handledTabIds)
    } else {
      refreshDraftSettingsWithoutInspection(trigger)
    }
    notify(.harnessReconciled)
    return retriedKinds
  }

  @MainActor
  private func refreshDraftSettingsWithoutInspection(
    _ trigger: HarnessSettingsOrAdapterChangeTrigger
  ) {
    for workspace in workspaces where trigger.matchesWorkspace(workspace.id) {
      let approvalPolicy = settingsStore.effective(override: workspace.settingsOverride)[
        SettingKeys.harnessApprovalPolicy]
      for tab in store.allTabs(in: workspace) {
        guard let body = tab.harnessBody, !body.isClosed, let current = body.draftEnvironment
        else { continue }
        body.updateDraftEnvironment(current) { draft, failure in
          draft.applyImplicitApprovalPolicy(approvalPolicy)
          return failure
        }
      }
    }
  }

  @MainActor
  func refreshFallbackUnavailableHarnessTabs() {
    guard !isTerminatingHarness else { return }
    let path = harnessAdapterResolver.pathProvider()
    var didChange = false
    for workspace in workspaces {
      let drafts = store.allTabs(in: workspace).compactMap { tab -> (HarnessTabBody, String?)? in
        guard let body = tab.harnessBody, !body.isClosed, !body.isConnecting,
          case .allFallbackCandidatesUnavailable = body.connectFailure
        else { return nil }
        return (body, tab.cwd)
      }
      guard !drafts.isEmpty else { continue }
      let inspect = harnessInspector(for: workspace, path: path)
      for (body, cwd) in drafts {
        let inspection = inspect(cwd)
        let before = body.connectFailure
        body.updateDraftEnvironment(inspection.environment) { draft, failure in
          inspection.refreshFreshDraft(&draft, failure: failure, availabilityChanged: false)
        }
        didChange = didChange || body.connectFailure != before
      }
    }
    if didChange { notify(.harnessReconciled) }
    rescheduleFallbackRecoveryCheck()
  }

  @MainActor
  func rescheduleFallbackRecoveryCheck() {
    let scheduler = harnessRuntime.fallbackRecoveryScheduler
    guard !isTerminatingHarness else {
      scheduler.cancel()
      return
    }
    let earliest = store.allTabs().compactMap { ref -> Date? in
      guard let body = ref.tab.harnessBody, !body.isClosed, !body.isConnecting,
        case .allFallbackCandidatesUnavailable(let recoveryAt?, _)? = body.connectFailure
      else { return nil }
      return recoveryAt
    }.min()
    scheduler.schedule(at: earliest, now: harnessRuntime.usageStore.now()) { [weak self] in
      self?.refreshFallbackUnavailableHarnessTabs()
    }
  }

  @MainActor
  private func inspectHarnessWorkspaces(
    for trigger: HarnessSettingsOrAdapterChangeTrigger
  ) -> [ObjectIdentifier: HarnessWorkspaceInspection] {
    let targets = workspaces.filter { workspace in
      trigger.matchesWorkspace(workspace.id)
        && store.allTabs(in: workspace).contains { $0.harnessBody?.draftConfig != nil }
    }
    guard !targets.isEmpty else { return [:] }
    let path = harnessAdapterResolver.pathProvider()
    var result: [ObjectIdentifier: HarnessWorkspaceInspection] = [:]
    for workspace in targets {
      let inspect = harnessInspector(for: workspace, path: path)
      for tab in store.allTabs(in: workspace) where tab.harnessBody?.draftConfig != nil {
        result[ObjectIdentifier(tab)] = inspect(tab.cwd)
      }
    }
    return result
  }

  @MainActor
  private func autoRetryHarnessCandidates(
    _ trigger: HarnessSettingsOrAdapterChangeTrigger,
    inspections: [ObjectIdentifier: HarnessWorkspaceInspection],
    handledTabIds: inout Set<ObjectIdentifier>
  ) -> Set<HarnessAgentKind> {
    var seen: Set<ObjectIdentifier> = []
    let candidates = [pendingAdapterRetryTab, activeTab].compactMap { tab -> WorkspaceTab? in
      guard let tab, seen.insert(ObjectIdentifier(tab)).inserted else { return nil }
      return tab
    }
    var retriedKinds: Set<HarnessAgentKind> = []
    for tab in candidates {
      guard tab.activated, let body = tab.harnessBody, !body.isClosed, !body.isConnecting,
        let wsIndex = store.workspaceIndex(of: tab)
      else { continue }
      let workspace = workspaces[wsIndex]
      guard trigger.matchesWorkspace(workspace.id) else { continue }
      let outcome: AutoRetryOutcome
      switch body.binding {
      case .saved(let saved, let failure?):
        guard
          let requiredKind = Self.requiredAdapterKind(of: saved, failure: failure),
          trigger.changedAdapterKinds.contains(requiredKind),
          harnessRuntime.inspectAdapters(settings: harnessTabSettings(for: tab))[requiredKind]?
            .isAvailable == true
        else { continue }
        retryHarnessConnect(for: tab)
        outcome = body.isConnecting ? .started(requiredKind) : .notStarted
      case .fresh(let draft, _, let failure?) where Self.isAdapterRetryableFailure(failure):
        guard let inspection = inspections[ObjectIdentifier(tab)],
          Self.canAutoRetryFreshTab(
            draft: draft, failure: failure, trigger: trigger, inspection: inspection)
        else { continue }
        handledTabIds.insert(ObjectIdentifier(tab))
        outcome = autoRetryFreshTab(
          tab, body: body, draft: draft, workspace: workspace, inspection: inspection)
      default:
        continue
      }
      if outcome != .notStarted, tab === pendingAdapterRetryTab { pendingAdapterRetryTab = nil }
      if case .started(let kind) = outcome { retriedKinds.insert(kind) }
    }
    return retriedKinds
  }

  private enum AutoRetryOutcome: Equatable {
    case started(HarnessAgentKind)
    case returnedToDraft
    case notStarted
  }

  @MainActor
  private func autoRetryFreshTab(
    _ tab: WorkspaceTab,
    body: HarnessTabBody,
    draft: HarnessDraftConfig,
    workspace: Workspace,
    inspection: HarnessWorkspaceInspection
  ) -> AutoRetryOutcome {
    guard let input = body.firstInputToResend else {
      body.updateDraftEnvironment(inspection.environment) { draft, _ in
        draft.fillUnresolvedKind(from: inspection.makeInitialDraft())
        draft.applyImplicitApprovalPolicy(inspection.approvalPolicy)
        return nil
      }
      return .returnedToDraft
    }
    startFreshHarnessConnect(
      body: body, tab: tab, workspace: workspace, overrideDraft: draft,
      pendingFirstInput: input, preinspected: inspection)
    guard let target = body.connectingTarget else { return .notStarted }
    body.onChange?(.firstInputResent(input))
    return .started(target.kind)
  }

  @MainActor
  private func refreshFreshHarnessTabs(
    inspections: [ObjectIdentifier: HarnessWorkspaceInspection],
    excluding handledTabIds: Set<ObjectIdentifier>
  ) {
    for workspace in workspaces {
      for tab in store.allTabs(in: workspace)
      where !handledTabIds.contains(ObjectIdentifier(tab)) {
        guard let inspection = inspections[ObjectIdentifier(tab)],
          let body = tab.harnessBody, !body.isClosed
        else { continue }
        body.updateDraftEnvironment(inspection.environment) { draft, failure in
          inspection.refreshFreshDraft(&draft, failure: failure, availabilityChanged: true)
        }
      }
    }
  }

  private static func isAdapterRetryableFailure(_ failure: HarnessConnectFailure) -> Bool {
    switch failure {
    case .adapterNotInstalled, .adapterSetupRequired: true
    case .allFallbackCandidatesUnavailable(_, let hasAdapterProblemOnly): hasAdapterProblemOnly
    case .folderMissing, .repositoryUntrusted, .other: false
    }
  }

  private static func canAutoRetryFreshTab(
    draft: HarnessDraftConfig,
    failure: HarnessConnectFailure,
    trigger: HarnessSettingsOrAdapterChangeTrigger,
    inspection: HarnessWorkspaceInspection
  ) -> Bool {
    if case .allFallbackCandidatesUnavailable = failure {
      if case .launch = inspection.resolveRootLaunch(for: draft) { return true }
      return false
    }
    let target = draft.kind.map { failure.focusKind ?? $0 }
    return trigger.changedAdapterKinds.contains { kind in
      (target == nil || kind == target)
        && inspection.environment.adapterStatuses[kind]?.isAvailable == true
    }
  }

  static func requiredAdapterKind(
    of saved: HarnessSavedConversation, failure: HarnessConnectFailure
  ) -> HarnessAgentKind? {
    switch failure {
    case .adapterNotInstalled(let kind): kind
    case .adapterSetupRequired(let error):
      error.focusKind ?? saved.sessions.first(where: { $0.id == "s1" })?.kind
    case .allFallbackCandidatesUnavailable, .folderMissing, .repositoryUntrusted, .other: nil
    }
  }
}

enum HarnessSettingsOrAdapterChangeTrigger: Equatable {
  case adapterAvailabilityChanged(Set<HarnessAgentKind>)
  case adapterCommandChanged(kind: HarnessAgentKind, affectedWorkspaces: Set<UUID>)
  case approvalPolicyChanged(scope: SettingsScope, workspaceId: UUID)
  case fallbackSettingsChanged(SettingID)

  static func adapterCommandKind(for settingID: SettingID) -> HarnessAgentKind? {
    switch settingID {
    case .harnessAdapterCommandClaude: .claude
    case .harnessAdapterCommandCodex: .codex
    case .harnessAdapterCommandAgy: .agy
    default: nil
    }
  }

  static func from(
    settingID: SettingID, scope: SettingsScope, workspaceId: UUID,
    affectedWorkspaces: Set<UUID>? = nil
  ) -> HarnessSettingsOrAdapterChangeTrigger? {
    if let kind = adapterCommandKind(for: settingID) {
      return .adapterCommandChanged(
        kind: kind, affectedWorkspaces: affectedWorkspaces ?? [workspaceId])
    }
    switch settingID {
    case .harnessApprovalPolicy:
      return .approvalPolicyChanged(scope: scope, workspaceId: workspaceId)
    case .harnessFallbackThreshold, .harnessFallbackOverage:
      return .fallbackSettingsChanged(settingID)
    default:
      return nil
    }
  }

  var reinspectAdapters: Bool {
    switch self {
    case .adapterAvailabilityChanged, .adapterCommandChanged: true
    case .approvalPolicyChanged, .fallbackSettingsChanged: false
    }
  }

  var changedAdapterKinds: Set<HarnessAgentKind> {
    switch self {
    case .adapterAvailabilityChanged(let kinds): kinds
    case .adapterCommandChanged(let kind, _): [kind]
    case .approvalPolicyChanged, .fallbackSettingsChanged: []
    }
  }

  func matchesWorkspace(_ workspaceId: UUID) -> Bool {
    switch self {
    case .adapterAvailabilityChanged, .fallbackSettingsChanged:
      true
    case .adapterCommandChanged(_, let affectedWorkspaces):
      affectedWorkspaces.contains(workspaceId)
    case .approvalPolicyChanged(let scope, let targetId):
      scope == .global || workspaceId == targetId
    }
  }
}
