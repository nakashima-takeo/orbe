import Foundation

@MainActor
final class HarnessHubRegistry {
  enum Entry {
    case starting(HarnessHub)
    case active(HarnessHub)
    case stopping(hub: HarnessHub, task: Task<Void, Never>)
  }

  let store: HarnessConversationStore?
  let configStore: HarnessConfigStore?
  let pluginPackageUsage = HarnessPluginPackageUsage()
  private let userRoot: () -> URL
  var entries: [String: Entry] = [:]
  var orphanedStoppingHubs: [ObjectIdentifier: (hub: HarnessHub, task: Task<Void, Never>)] = [:]
  private var modelChoiceObservationSeq: UInt64 = 0
  var modelCaches: [HarnessAgentKind: [HarnessCachedModelChoice]] = [:]
  var lastObservedQuotaModelHints = QuotaModelHintsObservation(global: .empty, byHub: [:])
  var shutdownAllCount = 0
  private(set) var isTerminating = false
  var onUsageSignal: ((HarnessUsageSignal) -> Void)? {
    didSet { usageSignalWithOutcome = nil }
  }
  var usageSignalWithOutcome:
    (@MainActor (HarnessUsageSignal) -> HarnessUsageStore.RuntimeQuotaRecordOutcome?)?
  var onInquiryChange: ((HarnessInquiryQueue.Change) -> Void)?
  var agyQuotaVerifier:
    (@MainActor (String?, HarnessAgyUsageCommand, UUID) async -> HarnessAgyExhaustionVerification)?
  var onModelCacheUpdated: HarnessModelChoiceObserver?
  var onQuotaModelHintsChanged: (@MainActor (HarnessAgentKind, Set<ObjectIdentifier>) -> Void)?
  var listModelsProvider:
    (@MainActor (HarnessListModelsInput, UUID, HarnessHub) async throws -> String)?
  var fallbackLaunchContextProvider:
    (@MainActor (UUID, HarnessHub?) -> HarnessFallbackLaunchContext?)?
  var probeSourceProvider: (@MainActor (HarnessAgentKind, UUID, String?) -> HarnessProbeSource?)?
  var effortCandidatesProvider:
    (@MainActor (HarnessProbeSource, String) -> HarnessEffortCandidates?)?
  var agentModelOptionsProbe:
    (
      @MainActor (HarnessAgentKind, HarnessModelProbeCondition, UUID, String?) async ->
        HarnessModelProbeResponse?
    )?
  var onManualModelSelection: (@MainActor (HarnessAgentKind, String?) -> Void)?
  var effortPolicyProvider: (@MainActor (HarnessProbeSource?, Bool) -> HarnessEffortPolicy)?
  var onEffortObserved: (@MainActor (HarnessEffortObservation) -> Void)?
  var onConnectionsChanged: (@MainActor () -> Void)?
  var recoveryServicesProvider: (@MainActor (UUID) -> HarnessRecoveryServices)?
  var hookRunner: HarnessHookRunner?
  var adapterConfiguration: HarnessAdapterConfigurationState?

  var isShuttingDown: Bool { isTerminating || shutdownAllCount > 0 }
  var hasAnyLiveEntries: Bool { !entries.isEmpty || !orphanedStoppingHubs.isEmpty }

  func markTerminating() {
    isTerminating = true
  }

  init(
    store: HarnessConversationStore? = nil,
    configStore: HarnessConfigStore? = nil,
    userRoot: @escaping () -> URL = { HomeFolder.url }
  ) {
    self.store = store
    self.configStore = configStore
    self.userRoot = userRoot
    if let store {
      for (kind, record) in store.modelCaches {
        modelCaches[kind] = [HarnessCachedModelChoice(choice: record.choice, source: .stored)]
      }
    }
    lastObservedQuotaModelHints = captureQuotaModelHintsObservation()
  }

  var activeHubs: [HarnessHub] {
    entries.values.compactMap { entry in
      if case .active(let hub) = entry { return hub }
      return nil
    }
  }

  var openConversationIds: Set<String> {
    Set(entries.keys)
  }

  func activeHub(for conversationId: String) -> HarnessHub? {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(conversationId)
    else {
      return nil
    }
    if case .active(let hub) = entries[canonical] { return hub }
    return nil
  }

  func openNew(_ options: HarnessHubOptions) async throws -> HarnessHub {
    guard !isShuttingDown else { throw HarnessHubError.registryShuttingDown }
    let canonicalId: String
    if let raw = options.conversationId {
      guard let parsed = HarnessConversationPersistence.canonicalUUIDString(raw) else {
        throw HarnessHubError.invalidConversationId(raw)
      }
      canonicalId = parsed
    } else {
      canonicalId = UUID().uuidString
    }
    guard entries[canonicalId] == nil else {
      throw HarnessHubError.conversationAlreadyOpen(canonicalId)
    }

    let resolvedProvider =
      options.contextProvider
      ?? makeContextProvider(
        tabCwd: options.cwd,
        workspaceRootPath: options.workspaceRootPath ?? options.cwd,
        workspaceId: options.workspaceId
      )
    let wiredOptions = options.withResolvedRegistryWiring(
      conversationId: canonicalId,
      contextProvider: resolvedProvider,
      store: options.store ?? store,
      onModelChoiceUpdated: options.onModelChoiceUpdated,
      onUsageSignal: makeUsageSignalCallback(forward: options.onUsageSignal)
    )
    let hub = try HarnessHub.makeNew(wiredOptions)
    wireRuntimeServices(hub: hub, forwardUsageSignal: options.onUsageSignal)
    return try await registerAndOpen(hub: hub, id: canonicalId, resumed: false) {
      try await hub.startRootSession()
    }
  }

  func openResumed(
    conversationId: String,
    options: HarnessHubResumeOptions
  ) async throws -> HarnessHub {
    guard !isShuttingDown else { throw HarnessHubError.registryShuttingDown }
    guard let canonicalId = HarnessConversationPersistence.canonicalUUIDString(conversationId)
    else {
      throw HarnessHubError.invalidConversationId(conversationId)
    }
    guard entries[canonicalId] == nil else {
      throw HarnessHubError.conversationAlreadyOpen(canonicalId)
    }
    let resolvedStore = options.store ?? store
    guard let resolvedStore else {
      throw HarnessStoreError.databaseUnavailable("no store attached")
    }
    let saved = try resolvedStore.loadConversation(id: canonicalId)
    return try await openResumed(saved: saved, options: options)
  }

  func openResumed(
    saved: HarnessSavedConversation,
    options: HarnessHubResumeOptions
  ) async throws -> HarnessHub {
    guard !isShuttingDown else { throw HarnessHubError.registryShuttingDown }
    guard let canonicalId = HarnessConversationPersistence.canonicalUUIDString(saved.id),
      canonicalId == saved.id
    else {
      throw HarnessHubError.invalidConversationId(saved.id)
    }
    guard entries[canonicalId] == nil else {
      throw HarnessHubError.conversationAlreadyOpen(canonicalId)
    }

    let effectiveWorkspaceRootPath =
      options.contextWorkspaceRootPath.flatMap { $0.isEmpty ? nil : $0 }
      ?? saved.workspaceRootPath
    let resolvedProvider =
      options.contextProvider
      ?? makeContextProvider(
        tabCwd: saved.cwd,
        workspaceRootPath: effectiveWorkspaceRootPath,
        workspaceId: options.contextWorkspaceId ?? saved.workspaceId
      )
    let wiredOptions = options.withResolvedRegistryWiring(
      contextProvider: resolvedProvider,
      store: options.store ?? store,
      onModelChoiceUpdated: options.onModelChoiceUpdated,
      onUsageSignal: makeUsageSignalCallback(forward: options.onUsageSignal)
    )
    let hub = try HarnessHub.makeResumed(saved: saved, options: wiredOptions)
    wireRuntimeServices(hub: hub, forwardUsageSignal: options.onUsageSignal)
    return try await registerAndOpen(hub: hub, id: canonicalId, resumed: true) {
      try await hub.openResumedRootSession()
    }
  }

  func deleteConversation(id: String) throws {
    guard let canonicalId = HarnessConversationPersistence.canonicalUUIDString(id) else {
      throw HarnessHubError.invalidConversationId(id)
    }
    guard entries[canonicalId] == nil else {
      throw HarnessHubError.conversationCurrentlyOpen(canonicalId)
    }
    guard let store else {
      throw HarnessStoreError.databaseUnavailable("no store attached")
    }
    try store.deleteConversation(id: canonicalId)
  }

  private func registerAndOpen(
    hub: HarnessHub,
    id: String,
    resumed: Bool,
    open: () async throws -> Void
  ) async throws -> HarnessHub {
    wireFatalShutdown(hub: hub, id: id)
    entries[id] = .starting(hub)
    do {
      try await open()
    } catch {
      if hub.hasAnyAdapterInUse || (hub.shutdownTask != nil && !hub.isShutdownComplete) {
        _ = beginShutdown(hub: hub)
      } else {
        removeIfSameStarting(id: id, hub: hub)
      }
      throw error
    }
    guard !isShuttingDown, !hub.isClosing,
      case .starting(let current) = entries[id], current === hub
    else {
      if let task = beginShutdown(hub: hub) {
        await task.value
      }
      throw HarnessHubError.hubClosed
    }
    entries[id] = .active(hub)
    emitQuotaModelHintsChangeIfNeeded()
    hub.emitRootQuotaConnectedSignalIfSupported()
    hub.emitHook(.sessionStart(resumed: resumed), for: hub.rootSession)
    return hub
  }

  private func wireFatalShutdown(hub: HarnessHub, id: String) {
    hub.onFatalShutdownStarted = { [weak self, weak hub] task in
      guard let self, let hub else { return }
      switch self.entries[id] {
      case .starting(let current) where current === hub,
        .active(let current) where current === hub:
        self.entries[id] = .stopping(hub: hub, task: task)
        self.onConnectionsChanged?()
        if !self.isShuttingDown { self.emitQuotaModelHintsChangeIfNeeded() }
      case .stopping(let current, _) where current === hub:
        return
      default:
        _ = self.trackOrphanedStopping(hub, task: task)
        return
      }
      Task { @MainActor [weak self, weak hub] in
        await task.value
        guard let self, let hub else { return }
        self.removeIfSameStopping(id: id, hub: hub)
      }
    }
  }

  private func removeIfSameStarting(id: String, hub: HarnessHub) {
    if case .starting(let current) = entries[id], current === hub {
      entries.removeValue(forKey: id)
      onConnectionsChanged?()
    }
  }

  func removeIfSameStopping(id: String, hub: HarnessHub) {
    if case .stopping(let current, _) = entries[id], current === hub {
      entries.removeValue(forKey: id)
    }
  }

  @discardableResult
  func trackOrphanedStopping(
    _ hub: HarnessHub,
    task: Task<Void, Never>
  ) -> Task<Void, Never> {
    let key = ObjectIdentifier(hub)
    let trackedTask: Task<Void, Never>
    if let existing = orphanedStoppingHubs[key], existing.hub === hub {
      trackedTask = existing.task
    } else {
      orphanedStoppingHubs[key] = (hub: hub, task: task)
      trackedTask = task
    }
    return Task { @MainActor [weak self] in
      await trackedTask.value
      self?.removeIfSameOrphaned(key: key, hub: hub)
    }
  }

  func removeIfSameOrphaned(key: ObjectIdentifier, hub: HarnessHub) {
    if let current = orphanedStoppingHubs[key], current.hub === hub {
      orphanedStoppingHubs.removeValue(forKey: key)
    }
  }
}

extension HarnessHubRegistry {
  func activeHubIds(inWorkspaces workspaceIds: Set<UUID>) -> Set<ObjectIdentifier> {
    Set(
      activeHubs
        .filter { workspaceIds.contains($0.contextWorkspaceId) }
        .map(ObjectIdentifier.init))
  }

  func clearVerifiedModelChoicesIfNeeded(
    for reason: HarnessFallbackPolicyChangeReason,
    targetHubIds: Set<ObjectIdentifier>? = nil
  ) {
    guard case .adapterConfiguration(let changedKinds) = reason else { return }
    for hub in activeHubs {
      if let targetHubIds, !targetHubIds.contains(ObjectIdentifier(hub)) { continue }
      for kind in changedKinds { hub.clearVerifiedModelChoice(for: kind) }
    }
    lastObservedQuotaModelHints = captureQuotaModelHintsObservation()
  }

  func hubIds(
    forAgyTarget target: HarnessUsageStore.AgyTarget,
    resolveCommand: (UUID, String) -> HarnessUsageStore.AgyTarget
  ) -> Set<ObjectIdentifier> {
    Set(
      activeHubs.compactMap { hub in
        let scopedTarget = target.inDirectory(hub.cwd)
        let matchesConfigured = resolveCommand(hub.contextWorkspaceId, hub.cwd) == scopedTarget
        let matchesConnected = hub.sessionList.contains { session in
          guard session.kind == .agy, let adapter = session.connection?.adapterCommand else {
            return false
          }
          return HarnessUsageStore.AgyTarget.resolved(adapter.target) == scopedTarget
        }
        return matchesConfigured || matchesConnected ? ObjectIdentifier(hub) : nil
      })
  }

  func broadcastFallbackPolicyChange(
    _ reason: HarnessFallbackPolicyChangeReason, targetHubIds: Set<ObjectIdentifier>? = nil
  ) {
    clearVerifiedModelChoicesIfNeeded(for: reason, targetHubIds: targetHubIds)
    for hub in activeHubs {
      if let targetHubIds, !targetHubIds.contains(ObjectIdentifier(hub)) { continue }
      hub.handleFallbackPolicyChange(reason)
    }
  }

  func nextModelChoiceObservationSeq() -> UInt64 {
    modelChoiceObservationSeq &+= 1
    return modelChoiceObservationSeq
  }

  func applyClosureIfNeeded(
    id: String,
    hub: HarnessHub,
    closure: HarnessConversationClosure?,
    workspaceRootPath: String?,
    matchingWorkspaceId: UUID? = nil
  ) {
    guard let closure, hub.isMaterialized, !hub.didRecordClosure else { return }
    let targetStore = hub.store ?? store
    let onlyIfOpen = !hub.hasEstablishedConnection
    if targetStore?.markClosed(
      id: id,
      closure: closure,
      workspaceRootPath: workspaceRootPath,
      matchingWorkspaceId: matchingWorkspaceId,
      onlyIfOpen: onlyIfOpen
    ) == true {
      hub.didRecordClosure = true
    }
  }

  func makeContextProvider(
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID
  ) -> HarnessContextProvider {
    guard let configStore else { return HarnessEmptyContextProvider() }
    return HarnessLiveContextProvider(
      tabCwd: tabCwd,
      workspaceRootPath: workspaceRootPath,
      workspaceId: workspaceId,
      configStore: configStore,
      pluginPackageUsage: pluginPackageUsage,
      userRoot: userRoot
    )
  }
}
