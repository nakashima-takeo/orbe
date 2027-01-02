import Foundation
import os

@MainActor
final class HarnessRuntime {
  nonisolated let conversationStore: HarnessConversationStore
  nonisolated let configStore: HarnessConfigStore
  nonisolated let hubRegistry: HarnessHubRegistry
  nonisolated let adapterResolver: HarnessAdapterResolver
  nonisolated let adapterManager: HarnessAdapterManager
  nonisolated let adapterCoordinator: HarnessAdapterCoordinator
  nonisolated let pluginCoordinator: HarnessPluginCoordinator
  nonisolated let adapterConfiguration: HarnessAdapterConfigurationState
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
  var updatesPluginsAutomatically = !StateDir.isIsolated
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
    adapterConfiguration: HarnessAdapterConfigurationState? = nil,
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
    pluginCoordinator = HarnessPluginCoordinator(
      configStore: configStore, packageUsage: hubRegistry.pluginPackageUsage,
      hasUsableDatabases: { [weak conversationStore, weak configStore] in
        conversationStore?.isAvailable == true && configStore?.isAvailable == true
      })
    let configuration =
      adapterConfiguration ?? usageStore?.adapterConfiguration ?? HarnessAdapterConfigurationState()
    self.adapterConfiguration = configuration
    self.usageStore =
      usageStore
      ?? HarnessUsageStore(
        provider: HarnessUsageProviderFactory.make(adapterResolver: adapterResolver),
        adapterConfiguration: configuration)
    self.modelProbeStore =
      modelProbeStore
      ?? HarnessModelProbeStore(
        provider: HarnessModelProbeProviderFactory.make(adapterResolver: adapterResolver))
    effortCatalog = HarnessEffortCatalog()
    self.hookRunner = hookRunner ?? HarnessHookRunner()
    hubRegistry.hookRunner = self.hookRunner
    hubRegistry.adapterConfiguration = configuration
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
      case .manualSelection, .defaultEfforts, .trust, .pluginEnablement, .pluginRegistration:
        break
      }
    }
    usageStore.onPolicyChange = { [weak self] key, isManual in
      guard let self else { return }
      let targets =
        key.kind == .agy
        ? self.hubRegistry.hubIds(forAgyTarget: key.target) { workspaceId, cwd in
          let command = self.effectiveSettingsForWorkspace(workspaceId)[
            SettingKeys.harnessAdapterCommandAgy]
          let adapter = self.usageStore.agyAdapterCommandProvider(command)?.inDirectory(cwd)
          return HarnessUsageStore.AgyTarget(command: command, adapter: adapter)
        }
        : nil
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
    usageStore.settleShellPATH = { _ = ShellPATH.shared.value(wait: .settled) }
    modelProbeStore.isAdapterMutating = isAdapterMutating
    hubRegistry.probeSourceProvider = { [weak self] kind, workspaceId, cwd in
      self?.probeSource(for: kind, workspaceId: workspaceId, cwd: cwd)
    }
    hubRegistry.setUsageSignalHandler { [weak usageStore] signal in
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
    modelProbeStore.liveModelChoice = { [weak hubRegistry] source in
      hubRegistry?.liveModelChoice(for: source.kind, validFor: source)
    }
    modelProbeStore.cachedModelChoice = { [weak hubRegistry] source in
      hubRegistry?.cachedModelChoice(for: source.kind, validFor: source)
    }
    modelProbeStore.probeSourceProvider = { [weak self] kind, command, workspaceId in
      self?.probeSource(for: kind, workspaceId: workspaceId, customAdapterCommand: command)
    }
    modelProbeStore.settleShellPATH = { _ = ShellPATH.shared.value(wait: .settled) }
    modelProbeStore.commitModelCache = { [weak hubRegistry] in
      hubRegistry?.commitModelCache(
        kind: $2.kind, choice: $0, origin: $1, source: $2, validity: $3, startedAt: $4) ?? .failed
    }
    modelProbeStore.effortCatalog = effortCatalog
    modelProbeStore.canLaunchCLI = { [weak configStore] folder in
      guard let config = configStore?.snapshot() else { return false }
      return HarnessSession.launchBlocker(in: folder) { config.trustBasis(of: $0) != nil } == nil
    }
    modelProbeStore.installTask = { [weak adapterCoordinator] kind in
      adapterCoordinator?.installTask(for: kind)
    }
    hubRegistry.onModelCacheUpdated = { [weak modelProbeStore] source, choice in
      guard !choice.options.isEmpty else { return }
      modelProbeStore?.clearFailure(for: source)
    }
    hubRegistry.onQuotaModelHintsChanged = { [weak self] kind, changedHubIds in
      self?.notifyFallbackPolicyChanged(.modelOptions(kind), targetHubIds: changedHubIds)
    }
    hubRegistry.listModelsProvider = { [weak self] input, workspaceId, hub in
      guard let self else { throw HarnessHubError.hubClosed }
      return try await self.listModels(input, workspaceId: workspaceId, currentHub: hub)
    }
    hubRegistry.agentModelOptionsProbe = { [weak self] kind, condition, workspaceId, cwd in
      guard let self else { return nil }
      let source = self.probeSource(for: kind, workspaceId: workspaceId, cwd: cwd)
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
      onFault: { Log.harness.error("conversation store fault: \($0, privacy: .private)") }
    )
    let configStore = HarnessConfigStore.open(
      onFault: { Log.harness.error("config store fault: \($0, privacy: .private)") }
    )
    let hubRegistry = HarnessHubRegistry(store: conversationStore, configStore: configStore)
    let adapterResolver = HarnessAdapterResolver()
    let adapterConfiguration = HarnessAdapterConfigurationState()
    let usageStore = HarnessUsageStore(
      provider: HarnessUsageProviderFactory.make(adapterResolver: adapterResolver),
      adapterConfiguration: adapterConfiguration)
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
      adapterConfiguration: adapterConfiguration,
      usageStore: usageStore,
      modelProbeStore: modelProbeStore,
      areSavedTabsKnown: areSavedTabsKnown
    )
  }

  var isTerminating: Bool {
    hubRegistry.isTerminating || adapterCoordinator.isTerminating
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
}

extension HarnessRuntime {
  func invalidateAdapterConfiguration(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all
  ) {
    adapterConfiguration.invalidate(for: kind, scope: scope)
    hubRegistry.expireConnectionCacheValidity(for: kind, scope: scope)
    usageStore.invalidateAdapterConfiguration(
      for: kind, scope: scope, advancesConfigurationGeneration: false)
    modelProbeStore.invalidateAdapterConfiguration(for: kind, scope: scope)
    hubRegistry.expireModelCache(for: kind, scope: scope)
    if kind == .claude { hubRegistry.emitQuotaModelHintsChangeIfNeeded() }
  }

  private func wireEffort() {
    effortCatalog.hasConnectedSession = { [weak hubRegistry] source in
      hubRegistry?.hasConnectedSession(matching: source) ?? false
    }
    hubRegistry.onConnectionsChanged = { [weak effortCatalog] in
      effortCatalog?.pruneDisconnectedExpired()
    }
    hubRegistry.effortPolicyProvider = { [weak self] source, isConnected in
      self?.effortPolicy(for: source, isConnected: isConnected)
        ?? HarnessEffortPolicy(defaults: [:], recommended: [:])
    }
    hubRegistry.effortCandidatesProvider = { [weak effortCatalog] source, model in
      effortCatalog?.fetchedCandidates(for: source)[model]
    }
    hubRegistry.onEffortObserved = { [weak effortCatalog] observation in
      effortCatalog?.record(observation)
    }
  }

  private func effortPolicy(
    for source: HarnessProbeSource?, isConnected: Bool
  ) -> HarnessEffortPolicy {
    let recommended: [HarnessAgentKind: [String: String]] =
      if let source {
        [
          source.kind: isConnected
            ? effortCatalog.recommendedEfforts(forConnected: source)
            : effortCatalog.recommendedEfforts(for: source)
        ]
      } else {
        [:]
      }
    return HarnessEffortPolicy(defaults: configStore.defaultEfforts, recommended: recommended)
  }

  func modelCatalog(
    settings: EffectiveSettings, workspaceId: UUID, currentHub: HarnessHub? = nil,
    cwd: String? = nil,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]? = nil
  ) -> HarnessModelCatalogSnapshot {
    HarnessModelCatalog.snapshot(
      adapterStatuses: adapterStatuses ?? inspectAdapters(settings: settings),
      hubRegistry: hubRegistry, currentHub: currentHub,
      source: {
        probeSource(
          for: $0, workspaceId: workspaceId, settings: settings, cwd: currentHub?.cwd ?? cwd)
      })
  }
}
