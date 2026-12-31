import Foundation

@MainActor
final class HarnessRuntime {
  nonisolated let conversationStore: HarnessConversationStore
  nonisolated let configStore: HarnessConfigStore
  nonisolated let hubRegistry: HarnessHubRegistry
  nonisolated let adapterResolver: HarnessAdapterResolver
  nonisolated let adapterManager: HarnessAdapterManager
  nonisolated let adapterCoordinator: HarnessAdapterCoordinator
  nonisolated let usageStore: HarnessUsageStore
  nonisolated let modelProbeStore: HarnessModelProbeStore
  nonisolated let effortCatalog: HarnessEffortCatalog
  let hookRunner: HarnessHookRunner
  var effectiveSettingsForWorkspace: @MainActor (UUID) -> EffectiveSettings = { _ in
    EffectiveSettings(SettingsLayer())
  }
  let areSavedTabsKnown: Bool
  var conversationsInTabs: @MainActor () -> Set<UUID>? = { nil }
  var allWorkspaceSettings: @MainActor () -> [EffectiveSettings] = { [] }
  var installsAdaptersAutomatically = !StateDir.isIsolated
  let policySignals = HarnessFallbackPolicySignals()
  var batchedPolicyChanges: [PolicyChange]?
  var onFallbackPolicyChanged: (@MainActor (HarnessFallbackPolicyChangeReason) -> Void)?
  let fallbackRecoveryScheduler = HarnessFallbackRecoveryScheduler()
  private var adapterPruneTask: Task<Void, Never>?
  private var didStartLaunchPrune = false

  init(
    conversationStore: HarnessConversationStore,
    configStore: HarnessConfigStore,
    hubRegistry: HarnessHubRegistry,
    adapterResolver: HarnessAdapterResolver,
    adapterManager: HarnessAdapterManager,
    adapterCoordinator: HarnessAdapterCoordinator? = nil,
    usageStore: HarnessUsageStore? = nil,
    modelProbeStore: HarnessModelProbeStore? = nil,
    hookRunner: HarnessHookRunner? = nil,
    areSavedTabsKnown: Bool = true
  ) {
    self.areSavedTabsKnown = areSavedTabsKnown
    self.conversationStore = conversationStore
    self.configStore = configStore
    self.hubRegistry = hubRegistry
    self.adapterResolver = adapterResolver
    self.adapterManager = adapterManager
    self.adapterCoordinator =
      adapterCoordinator ?? HarnessAdapterCoordinator(manager: adapterManager)
    self.usageStore =
      usageStore
      ?? HarnessUsageStore(
        provider: HarnessUsageProviderFactory.make(adapterResolver: adapterResolver))
    self.modelProbeStore =
      modelProbeStore
      ?? HarnessModelProbeStore(
        provider: HarnessModelProbeProviderFactory.make(adapterResolver: adapterResolver))
    effortCatalog = HarnessEffortCatalog(store: conversationStore)
    self.hookRunner = hookRunner ?? HarnessHookRunner()
    hubRegistry.hookRunner = self.hookRunner
    wireUsageStore()
    wireModelProbeStore()
    wireFallbackPolicy()
    wireEffort()
  }

  func inspectAdapters(
    settings: EffectiveSettings, path: String? = nil
  ) -> [HarnessAgentKind: HarnessAdapterStatus] {
    adapterResolver.inspectAll(
      settings: settings, installingKinds: adapterCoordinator.installingKinds, path: path)
  }

  func makeAdapterLauncher(
    settings: @escaping @MainActor () -> EffectiveSettings
  ) -> HarnessAdapterLauncher {
    { [adapterResolver, adapterCoordinator] kind in
      while true {
        do {
          return try adapterResolver.resolveCommand(for: kind, settings: settings())
        } catch HarnessAdapterError.adapterNotInstalled {
          guard let install = adapterCoordinator.installTask(for: kind) else {
            throw HarnessAdapterError.adapterNotInstalled(kind)
          }
          try await HarnessTaskWait.value(of: install)
        }
      }
    }
  }

  private func wireFallbackPolicy() {
    _ = configStore.addChangeObserver { [weak self] kind in
      switch kind {
      case .fallbackPriorities, .reservedPools, .databaseFault:
        self?.notifyFallbackPolicyChanged(.config(kind))
      case .fallbackPriorityNotes:
        self?.policySignals.bump()
      case .manualSelection, .defaultEfforts, .trust, .pluginEnablement:
        break
      }
    }
    usageStore.onPolicyChange = { [weak self] key, isManual in
      guard let self else { return }
      let targets = key.kind == .agy ? self.hubRegistry.hubIds(forAgyCommand: key.agyCommand) : nil
      self.notifyFallbackPolicyChanged(.usage(key.kind, isManual: isManual), targetHubIds: targets)
    }
    hubRegistry.fallbackLaunchContextProvider = { [weak self] workspaceId, hub in
      self?.fallbackLaunchContext(workspaceId: workspaceId, preferredHub: hub)
    }
    hubRegistry.onManualModelSelection = { [weak configStore] kind, model in
      try? configStore?.recordManualSelection(kind: kind, model: model)
    }
    hubRegistry.recoveryServicesProvider = { [weak self] workspaceId in
      self?.recoveryServices(workspaceId: workspaceId) ?? .standalone
    }
  }

  func setCustomAdapterCommandProvider(
    _ provider: @escaping @MainActor (HarnessAgentKind) -> String?
  ) {
    usageStore.customAdapterCommandProvider = provider
    modelProbeStore.customAdapterCommandProvider = provider
  }

  private func wireUsageStore() {
    usageStore.liveQuotaConnection = { [weak hubRegistry] kind in
      hubRegistry?.activeQuotaCapableConnection(for: kind)
    }
    usageStore.modelHintsProvider = { [weak hubRegistry] in
      hubRegistry?.quotaModelHints(preferredHub: nil) ?? .empty
    }
    let isAdapterMutating: @MainActor (HarnessAgentKind) -> Bool = { [weak self] kind in
      self?.isAdapterMutating(kind) ?? false
    }
    usageStore.isAdapterMutating = isAdapterMutating
    usageStore.agyAdapterCommandProvider = { [adapterResolver] customCommand in
      try? adapterResolver.resolveCommand(
        for: .agy, customCommand: customCommand, path: adapterResolver.pathProvider())
    }
    modelProbeStore.isAdapterMutating = isAdapterMutating
    hubRegistry.probeSourceProvider = { [weak self] kind, workspaceId in
      self?.probeSource(for: kind, workspaceId: workspaceId)
    }
    hubRegistry.onUsageSignal = { [weak usageStore] signal in
      usageStore?.handleSignal(signal)
    }
    hubRegistry.agyQuotaVerifier = { [weak usageStore] model, usage, workspaceId in
      await usageStore?.verifyAgyQuotaExhaustion(
        forModel: model, workspaceId: workspaceId, usage: usage) ?? .inconclusive
    }
  }

  private func isAdapterMutating(_ kind: HarnessAgentKind) -> Bool {
    adapterManager.isMutating(kind: kind) || adapterCoordinator.isOperationActive(for: kind)
  }

  private func wireModelProbeStore() {
    modelProbeStore.liveModelChoice = { [weak hubRegistry] kind in
      hubRegistry?.liveModelChoice(for: kind)
    }
    modelProbeStore.cachedModelChoice = { [weak hubRegistry] kind in
      hubRegistry?.cachedModelChoice(for: kind)
    }
    modelProbeStore.probeSourceProvider = { [weak self] kind, command in
      self?.probeSource(for: kind, workspaceId: nil, customAdapterCommand: command)
    }
    modelProbeStore.settleShellPATH = { _ = ShellPATH.shared.value(wait: .settled) }
    modelProbeStore.commitModelCache = { [weak hubRegistry] choice, origin, source in
      hubRegistry?.commitModelCache(
        kind: source.kind, choice: choice, origin: origin, source: source) ?? .failed
    }
    modelProbeStore.effortCatalog = effortCatalog
    modelProbeStore.canLaunchCLI = { [weak configStore] folder in
      guard let config = configStore?.snapshot() else { return false }
      return HarnessSession.launchBlocker(in: folder) { config.trustBasis(of: $0) != nil } == nil
    }
    modelProbeStore.installTask = { [weak adapterCoordinator] kind in
      adapterCoordinator?.installTask(for: kind)
    }
    hubRegistry.onModelCacheUpdated = { [weak modelProbeStore] kind, choice in
      guard !choice.options.isEmpty else { return }
      modelProbeStore?.clearFailure(for: kind)
    }
    hubRegistry.onQuotaModelHintsChanged = { [weak self] kind, changedHubIds in
      self?.notifyFallbackPolicyChanged(.modelOptions(kind), targetHubIds: changedHubIds)
    }
    hubRegistry.listModelsProvider = { [weak self] input, workspaceId, hub in
      guard let self else { throw HarnessHubError.hubClosed }
      return try await self.listModels(input, workspaceId: workspaceId, currentHub: hub)
    }
    hubRegistry.agentModelOptionsProbe = { [weak self] kind, condition, workspaceId in
      guard let self else { return nil }
      let source = self.probeSource(for: kind, workspaceId: workspaceId)
      return await self.probeModels(from: source, condition: condition)
    }
  }

  static func open(for outcome: WorkspacePersistence.LoadOutcome) -> HarnessRuntime {
    let areSavedTabsKnown: Bool
    let heldIds: Set<String>
    switch outcome {
    case .loaded(let file):
      areSavedTabsKnown = true
      heldIds = Set(
        file.workspaces.flatMap { ws in
          ws.tabs.compactMap { $0.conversationId?.uuidString }
        })
    case .absentOrEmpty:
      areSavedTabsKnown = true
      heldIds = []
    case .unusable:
      areSavedTabsKnown = false
      heldIds = []
    }
    let conversationStore = HarnessConversationStore.open(
      pruneOnOpen: areSavedTabsKnown,
      holding: heldIds,
      onFault: { NSLog("%@", "[harness] conversation store fault: \($0)") }
    )
    let configStore = HarnessConfigStore.open(
      onFault: { NSLog("%@", "[harness] config store fault: \($0)") }
    )
    let hubRegistry = HarnessHubRegistry(store: conversationStore, configStore: configStore)
    let adapterResolver = HarnessAdapterResolver()
    let usageStore = HarnessUsageStore(
      provider: HarnessUsageProviderFactory.make(adapterResolver: adapterResolver))
    let modelProbeStore = HarnessModelProbeStore(
      provider: HarnessModelProbeProviderFactory.make(adapterResolver: adapterResolver))
    let adapterManager = HarnessAdapterManager(
      isKindInUse: { [weak hubRegistry, weak usageStore, weak modelProbeStore] kind in
        (hubRegistry?.isKindInUse(kind) ?? true) || (usageStore?.isKindInUse(kind) ?? true)
          || (modelProbeStore?.isKindInUse(kind) ?? true)
      },
      canMutateAdapters: { [weak conversationStore, weak configStore] in
        (conversationStore?.isAvailable ?? false) && (configStore?.isAvailable ?? false)
      }
    )
    return HarnessRuntime(
      conversationStore: conversationStore,
      configStore: configStore,
      hubRegistry: hubRegistry,
      adapterResolver: adapterResolver,
      adapterManager: adapterManager,
      usageStore: usageStore,
      modelProbeStore: modelProbeStore,
      areSavedTabsKnown: areSavedTabsKnown
    )
  }

  var isTerminating: Bool {
    hubRegistry.isTerminating || adapterCoordinator.isTerminating
  }

  var needsDeferredShutdown: Bool {
    hubRegistry.hasAnyLiveEntries || adapterManager.hasActiveTasks
      || adapterCoordinator.hasPendingWork || usageStore.hasActiveProbes
      || modelProbeStore.hasActiveProbes || hookRunner.hasActiveRuns
  }

  @discardableResult
  func pruneUnusedAdaptersOnLaunch() -> Task<Void, Never>? {
    guard !isTerminating, !didStartLaunchPrune,
      conversationStore.isAvailable, configStore.isAvailable
    else { return nil }
    didStartLaunchPrune = true
    let manager = adapterManager
    let task = Task { @MainActor [weak self] in
      await manager.pruneUnusedGenerations()
      self?.adapterPruneTask = nil
    }
    adapterPruneTask = task
    return task
  }

  func cancelLaunchPrune() {
    adapterPruneTask?.cancel()
    adapterPruneTask = nil
  }

  func markTerminating() {
    cancelLaunchPrune()
    hubRegistry.markTerminating()
    adapterCoordinator.cancelAll()
    usageStore.markTerminating()
    modelProbeStore.markTerminating()
    hookRunner.markTerminating()
  }

  @discardableResult
  func beginShutdownAll() -> Task<Void, Never> {
    markTerminating()
    let hubTask = hubRegistry.beginShutdownAll()
    let coordinator = adapterCoordinator
    let usageStore = self.usageStore
    let modelProbeStore = self.modelProbeStore
    let hookRunner = self.hookRunner
    return Task { @MainActor in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await hubTask.value }
        group.addTask { @MainActor in await coordinator.cancelAllAndWait() }
        group.addTask { @MainActor in await usageStore.cancelAllAndWait() }
        group.addTask { @MainActor in await modelProbeStore.cancelAllAndWait() }
        group.addTask { @MainActor in await hookRunner.cancelAllAndWait() }
      }
    }
  }

  func finalizeForTermination() {
    markTerminating()
    fallbackRecoveryScheduler.cancel()
    hubRegistry.forceImmediateShutdownForExit()
    usageStore.forceImmediateShutdownForExit()
    modelProbeStore.forceImmediateShutdownForExit()
    conversationStore.close()
    configStore.close()
  }
}

extension HarnessRuntime {
  func invalidateAdapterConfiguration(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all
  ) {
    usageStore.invalidateAdapterConfiguration(for: kind, scope: scope)
    modelProbeStore.invalidateAdapterConfiguration(for: kind)
    hubRegistry.expireModelCache(for: kind, scope: scope)
  }

  private func wireEffort() {
    hubRegistry.effortPolicyProvider = { [weak configStore, weak effortCatalog] in
      HarnessEffortPolicy(
        defaults: configStore?.defaultEfforts ?? [:],
        recommended: effortCatalog?.recommendedEfforts ?? [:])
    }
    hubRegistry.effortCandidatesProvider = { [weak effortCatalog] kind, model in
      effortCatalog?.candidates(for: kind, model: model)
    }
    hubRegistry.onEffortObserved = { [weak effortCatalog] observation in
      effortCatalog?.record(observation)
    }
  }

  func modelCatalog(
    settings: EffectiveSettings,
    currentHub: HarnessHub? = nil
  ) -> HarnessModelCatalogSnapshot {
    HarnessModelCatalog.snapshot(
      settings: settings,
      adapterResolver: adapterResolver,
      installingKinds: adapterCoordinator.installingKinds,
      hubRegistry: hubRegistry,
      currentHub: currentHub
    )
  }
}
