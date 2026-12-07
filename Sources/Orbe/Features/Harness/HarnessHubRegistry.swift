import Foundation

/// プロセス内で生存中の `HarnessHub` を正規大文字 UUID で 3 状態管理し、
/// 同一会話の二重起動・削除を防ぎつつ CLI 別モデル候補キャッシュと一括終了を共有する。
@MainActor
final class HarnessHubRegistry {
  private enum Entry {
    case starting(HarnessHub)
    case active(HarnessHub)
    case stopping(hub: HarnessHub, task: Task<Void, Never>)
  }

  let store: HarnessConversationStore?
  let configStore: HarnessConfigStore?
  private let userRoot: () -> URL
  private var entries: [String: Entry] = [:]
  private var modelCaches: [HarnessAgentKind: HarnessModelChoice] = [:]
  private var shutdownAllCount = 0

  var isShuttingDown: Bool { shutdownAllCount > 0 }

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
        modelCaches[kind] = record.choice
      }
    }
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

  func cachedModelChoice(for kind: HarnessAgentKind) -> HarnessModelChoice? {
    modelCaches[kind]
  }

  func updateModelCache(kind: HarnessAgentKind, choice: HarnessModelChoice) {
    guard !choice.configId.isEmpty else { return }
    guard store?.updateModelCache(kind: kind, choice: choice) != false else { return }
    modelCaches[kind] = choice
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
    let wiredOptions = HarnessHubOptions(
      conversationId: canonicalId,
      cwd: options.cwd,
      workspaceId: options.workspaceId,
      workspaceRootPath: options.workspaceRootPath,
      kind: options.kind,
      model: options.model,
      defaultModels: options.defaultModels,
      adapterLauncher: options.adapterLauncher,
      contextProvider: resolvedProvider,
      store: options.store ?? store,
      relayBinaryPath: options.relayBinaryPath,
      processTiming: options.processTiming,
      cancelGrace: options.cancelGrace,
      onModelChoiceUpdated: makeModelCacheCallback(forward: options.onModelChoiceUpdated),
      onFatal: options.onFatal
    )
    let hub = try HarnessHub.makeNew(wiredOptions)
    return try await registerAndOpen(hub: hub, id: canonicalId) {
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

    let resolvedProvider =
      options.contextProvider
      ?? makeContextProvider(
        tabCwd: saved.cwd,
        workspaceRootPath: saved.workspaceRootPath,
        workspaceId: saved.workspaceId
      )
    let wiredOptions = HarnessHubResumeOptions(
      model: options.model,
      defaultModels: options.defaultModels,
      adapterLauncher: options.adapterLauncher,
      contextProvider: resolvedProvider,
      store: options.store ?? store,
      relayBinaryPath: options.relayBinaryPath,
      processTiming: options.processTiming,
      cancelGrace: options.cancelGrace,
      onModelChoiceUpdated: makeModelCacheCallback(forward: options.onModelChoiceUpdated),
      onFatal: options.onFatal
    )
    let hub = try HarnessHub.makeResumed(saved: saved, options: wiredOptions)
    return try await registerAndOpen(hub: hub, id: canonicalId) {
      try await hub.openResumedRootSession()
    }
  }

  func shutdown(
    conversationId: String,
    closure: HarnessConversationClosure? = nil,
    workspaceRootPath: String? = nil
  ) async {
    guard let canonicalId = HarnessConversationPersistence.canonicalUUIDString(conversationId)
    else {
      return
    }
    guard let entry = entries[canonicalId] else {
      if let closure {
        _ = store?.markClosed(
          id: canonicalId,
          closure: closure,
          workspaceRootPath: workspaceRootPath,
          onlyIfOpen: true
        )
      }
      return
    }

    let hub: HarnessHub
    let task: Task<Void, Never>
    switch entry {
    case .starting(let current), .active(let current):
      hub = current
      hub.prepareShutdown()
      task = hub.startShutdownTask()
      entries[canonicalId] = .stopping(hub: hub, task: task)
    case .stopping(let current, let existingTask):
      hub = current
      task = existingTask
    }

    applyClosureIfNeeded(
      id: canonicalId,
      hub: hub,
      closure: closure,
      workspaceRootPath: workspaceRootPath
    )
    await task.value
    removeIfSameStopping(id: canonicalId, hub: hub)
  }

  private struct PendingShutdown {
    let id: String
    let hub: HarnessHub
    let task: Task<Void, Never>
  }

  /// 全 `.starting`/`.active` へ先に同期 `prepareShutdown()` を実行してから全件のプロセス停止を並列待機する。
  func shutdownAll() async {
    shutdownAllCount += 1
    defer { shutdownAllCount -= 1 }

    var pending: [PendingShutdown] = []
    for (id, entry) in entries {
      switch entry {
      case .starting(let hub), .active(let hub):
        hub.prepareShutdown()
        let task = hub.startShutdownTask()
        entries[id] = .stopping(hub: hub, task: task)
        pending.append(PendingShutdown(id: id, hub: hub, task: task))
      case .stopping(let hub, let task):
        pending.append(PendingShutdown(id: id, hub: hub, task: task))
      }
    }

    await withTaskGroup(of: Void.self) { group in
      for item in pending {
        group.addTask { await item.task.value }
      }
    }
    for item in pending {
      removeIfSameStopping(id: item.id, hub: item.hub)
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
    open: () async throws -> Void
  ) async throws -> HarnessHub {
    wireFatalShutdown(hub: hub, id: id)
    entries[id] = .starting(hub)
    do {
      try await open()
    } catch {
      removeIfSameStarting(id: id, hub: hub)
      throw error
    }
    guard !isShuttingDown, !hub.isClosing,
      case .starting(let current) = entries[id], current === hub
    else {
      removeIfSameStarting(id: id, hub: hub)
      await hub.shutdown()
      throw HarnessHubError.hubClosed
    }
    entries[id] = .active(hub)
    return hub
  }

  private func wireFatalShutdown(hub: HarnessHub, id: String) {
    hub.onFatalShutdownStarted = { [weak self, weak hub] task in
      guard let self, let hub else { return }
      switch self.entries[id] {
      case .starting(let current) where current === hub,
        .active(let current) where current === hub:
        self.entries[id] = .stopping(hub: hub, task: task)
      default:
        return
      }
      Task { @MainActor [weak self, weak hub] in
        await task.value
        guard let self, let hub else { return }
        self.removeIfSameStopping(id: id, hub: hub)
      }
    }
  }

  private func makeModelCacheCallback(
    forward: ((HarnessAgentKind, HarnessModelChoice) -> Void)?
  ) -> (HarnessAgentKind, HarnessModelChoice) -> Void {
    { [weak self] kind, choice in
      self?.modelCaches[kind] = choice
      forward?(kind, choice)
    }
  }

  private func removeIfSameStarting(id: String, hub: HarnessHub) {
    if case .starting(let current) = entries[id], current === hub {
      entries.removeValue(forKey: id)
    }
  }

  private func removeIfSameStopping(id: String, hub: HarnessHub) {
    if case .stopping(let current, _) = entries[id], current === hub {
      entries.removeValue(forKey: id)
    }
  }
}

extension HarnessHubRegistry {
  private func applyClosureIfNeeded(
    id: String,
    hub: HarnessHub,
    closure: HarnessConversationClosure?,
    workspaceRootPath: String?
  ) {
    guard let closure, hub.isMaterialized, !hub.didRecordClosure else { return }
    let targetStore = hub.store ?? store
    let onlyIfOpen = !hub.hasEstablishedConnection
    if targetStore?.markClosed(
      id: id,
      closure: closure,
      workspaceRootPath: workspaceRootPath,
      onlyIfOpen: onlyIfOpen
    ) == true {
      hub.didRecordClosure = true
    }
  }

  private func makeContextProvider(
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
      userRoot: userRoot
    )
  }
}
