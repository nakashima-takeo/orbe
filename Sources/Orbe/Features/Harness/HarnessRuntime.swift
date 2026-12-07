import Foundation

/// `WindowController` が所有するハーネス実行基盤 5 部品と起動時旧世代回収タスクの寿命コンテナ。
@MainActor
final class HarnessRuntime {
  nonisolated let conversationStore: HarnessConversationStore
  nonisolated let configStore: HarnessConfigStore
  nonisolated let hubRegistry: HarnessHubRegistry
  nonisolated let adapterResolver: HarnessAdapterResolver
  nonisolated let adapterManager: HarnessAdapterManager
  private var adapterPruneTask: Task<Void, Never>?
  private var didStartLaunchPrune = false

  init(
    conversationStore: HarnessConversationStore,
    configStore: HarnessConfigStore,
    hubRegistry: HarnessHubRegistry,
    adapterResolver: HarnessAdapterResolver,
    adapterManager: HarnessAdapterManager
  ) {
    self.conversationStore = conversationStore
    self.configStore = configStore
    self.hubRegistry = hubRegistry
    self.adapterResolver = adapterResolver
    self.adapterManager = adapterManager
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
    let adapterManager = HarnessAdapterManager(
      isKindInUse: { [weak hubRegistry] kind in
        hubRegistry?.isKindInUse(kind) ?? true
      }
    )
    return HarnessRuntime(
      conversationStore: conversationStore,
      configStore: configStore,
      hubRegistry: hubRegistry,
      adapterResolver: adapterResolver,
      adapterManager: adapterManager
    )
  }

  var needsDeferredShutdown: Bool {
    hubRegistry.hasAnyLiveEntries || adapterManager.hasActiveTasks
  }

  /// 会話 DB・設定 DB 双方の SQLite `EXCLUSIVE` ロック取得済み（`isAvailable`）を
  /// 同一 `StateDir` 多重起動に対する fail-closed 排他条件として実行する。
  @discardableResult
  func pruneUnusedAdaptersOnLaunch() -> Task<Void, Never>? {
    guard !hubRegistry.isTerminating, !didStartLaunchPrune,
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

  @discardableResult
  func beginShutdownAll() -> Task<Void, Never> {
    cancelLaunchPrune()
    adapterManager.cancelAll()
    let hubTask = hubRegistry.beginShutdownAll()
    let manager = adapterManager
    return Task { @MainActor in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await hubTask.value }
        group.addTask { @MainActor in await manager.cancelAllAndWait() }
      }
    }
  }

  func finalizeForTermination() {
    cancelLaunchPrune()
    adapterManager.cancelAll()
    hubRegistry.forceImmediateShutdownForExit()
    conversationStore.close()
    configStore.close()
  }
}
