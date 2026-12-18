import Foundation

/// `WindowController` が所有するハーネス実行基盤と起動時旧世代回収タスクの寿命コンテナ。
@MainActor
final class HarnessRuntime {
  nonisolated let conversationStore: HarnessConversationStore
  nonisolated let configStore: HarnessConfigStore
  nonisolated let hubRegistry: HarnessHubRegistry
  nonisolated let adapterResolver: HarnessAdapterResolver
  nonisolated let adapterManager: HarnessAdapterManager
  nonisolated let adapterCoordinator: HarnessAdapterCoordinator
  /// 3 CLI のプラン使用量（アプリ全体で共有）。
  nonisolated let usageStore: HarnessUsageStore
  private var adapterPruneTask: Task<Void, Never>?
  private var didStartLaunchPrune = false

  init(
    conversationStore: HarnessConversationStore,
    configStore: HarnessConfigStore,
    hubRegistry: HarnessHubRegistry,
    adapterResolver: HarnessAdapterResolver,
    adapterManager: HarnessAdapterManager,
    adapterCoordinator: HarnessAdapterCoordinator? = nil,
    usageStore: HarnessUsageStore? = nil
  ) {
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
    wireUsageStore()
  }

  /// 使用量ストアへライブ接続の貸し出し・アダプタ変異中判定を、会話レジストリへ使用量通知の受け口を結線する。
  private func wireUsageStore() {
    let hubRegistry = self.hubRegistry
    let adapterManager = self.adapterManager
    let adapterCoordinator = self.adapterCoordinator
    let usageStore = self.usageStore
    usageStore.liveQuotaConnection = { [weak hubRegistry] kind in
      hubRegistry?.activeQuotaCapableConnection(for: kind)
    }
    usageStore.isAdapterMutating = { [weak adapterManager, weak adapterCoordinator] kind in
      (adapterManager?.isMutating(kind: kind) ?? false)
        || (adapterCoordinator?.isOperationActive(for: kind) ?? false)
    }
    hubRegistry.onUsageSignal = { [weak usageStore] signal in
      usageStore?.handleSignal(signal)
    }
  }

  static func open(for outcome: WorkspacePersistence.LoadOutcome) -> HarnessRuntime {
    let pruneOnOpen: Bool
    let heldIds: Set<String>
    switch outcome {
    case .loaded(let file):
      pruneOnOpen = true
      heldIds = Set(
        file.workspaces.flatMap { ws in
          ws.tabs.compactMap { $0.conversationId?.uuidString }
        })
    case .absentOrEmpty:
      pruneOnOpen = true
      heldIds = []
    case .unusable:
      pruneOnOpen = false
      heldIds = []
    }
    let conversationStore = HarnessConversationStore.open(
      pruneOnOpen: pruneOnOpen,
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
    let adapterManager = HarnessAdapterManager(
      isKindInUse: { [weak hubRegistry, weak usageStore] kind in
        (hubRegistry?.isKindInUse(kind) ?? true) || (usageStore?.isKindInUse(kind) ?? true)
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
      usageStore: usageStore
    )
  }

  var isTerminating: Bool {
    hubRegistry.isTerminating || adapterCoordinator.isTerminating
  }

  var needsDeferredShutdown: Bool {
    hubRegistry.hasAnyLiveEntries || adapterManager.hasActiveTasks
      || adapterCoordinator.hasPendingWork || usageStore.hasActiveProbes
  }

  func modelCatalog(
    settings: EffectiveSettings,
    currentHub: HarnessHub? = nil
  ) -> HarnessModelCatalogSnapshot {
    HarnessModelCatalog.snapshot(
      settings: settings,
      adapterResolver: adapterResolver,
      hubRegistry: hubRegistry,
      currentHub: currentHub
    )
  }

  /// 会話 DB・設定 DB 双方の SQLite `EXCLUSIVE` ロック取得済み（`isAvailable`）を
  /// 同一 `StateDir` 多重起動に対する fail-closed 排他条件として実行する。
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
  }

  @discardableResult
  func beginShutdownAll() -> Task<Void, Never> {
    markTerminating()
    let hubTask = hubRegistry.beginShutdownAll()
    let coordinator = adapterCoordinator
    let usageStore = self.usageStore
    return Task { @MainActor in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await hubTask.value }
        group.addTask { @MainActor in await coordinator.cancelAllAndWait() }
        group.addTask { @MainActor in await usageStore.cancelAllAndWait() }
      }
    }
  }

  func finalizeForTermination() {
    markTerminating()
    hubRegistry.forceImmediateShutdownForExit()
    usageStore.forceImmediateShutdownForExit()
    conversationStore.close()
    configStore.close()
  }
}
