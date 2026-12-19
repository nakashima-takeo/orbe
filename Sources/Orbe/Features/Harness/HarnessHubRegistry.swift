import Foundation

/// プロセス内で生存中の `HarnessHub` を正規大文字 UUID で 3 状態管理し、
/// 同一会話の二重起動・削除を防ぎつつ CLI 別モデル候補キャッシュと一括終了を共有する。
@MainActor
final class HarnessHubRegistry {
  enum Entry {
    case starting(HarnessHub)
    case active(HarnessHub)
    case stopping(hub: HarnessHub, task: Task<Void, Never>)
  }

  let store: HarnessConversationStore?
  let configStore: HarnessConfigStore?
  private let userRoot: () -> URL
  var entries: [String: Entry] = [:]
  var orphanedStoppingHubs: [ObjectIdentifier: (hub: HarnessHub, task: Task<Void, Never>)] = [:]
  private var modelCaches: [HarnessAgentKind: HarnessModelChoice] = [:]
  var shutdownAllCount = 0
  private(set) var isTerminating = false
  /// 全会話のプラン使用量通知の受け口（アプリ共有の使用量ストアへ結線する）。
  var onUsageSignal: ((HarnessUsageSignal) -> Void)?
  /// `agy` の警告文言を受けたターンの利用枠裏取り口（アプリ共有の使用量ストアへ結線する）。
  var agyQuotaVerifier: (@MainActor (String?) async -> HarnessAgyExhaustionVerification)?
  /// 稼働中の会話が報告したモデル候補の受け口（モデル候補ストアへ結線する）。
  var onModelCacheUpdated: ((HarnessAgentKind, HarnessModelChoice) -> Void)?
  /// `ListModels` の応答生成口（呼び出し元会話の workspace ID と会話を受け取る）。
  var listModelsProvider:
    (@MainActor (HarnessListModelsInput, UUID, HarnessHub) async throws -> String)?
  /// 役割あり子の新規起動で、呼び出し元 workspace の優先順と判定材料を引く口。
  var fallbackLaunchContextProvider: (@MainActor (UUID) -> HarnessFallbackLaunchContext?)?
  /// 手動のモデル切替・親ハンドオフの成功の受け口（直近手動選択の記録へ結線する）。
  var onManualModelSelection: (@MainActor (HarnessAgentKind, String?) -> Void)?
  /// 回復待ちの再確認が使う利用枠の取り直し口（呼び出し元 workspace の設定で組み立てる）。
  var recoveryServicesProvider: (@MainActor (UUID) -> HarnessRecoveryServices)?

  var isShuttingDown: Bool { isTerminating || shutdownAllCount > 0 }
  var hasAnyLiveEntries: Bool { !entries.isEmpty || !orphanedStoppingHubs.isEmpty }

  /// 終了確定を不可逆に記録する。一度立てたら戻さない。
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

  /// 判定材料の変更を稼働中の全会話へ同期で配る（回復待ちの再判定と停止バナーの再評価）。
  func broadcastFallbackPolicyChange(_ reason: HarnessFallbackPolicyChangeReason) {
    for hub in activeHubs {
      hub.handleFallbackPolicyChange(reason)
    }
  }

  func cachedModelChoice(for kind: HarnessAgentKind) -> HarnessModelChoice? {
    modelCaches[kind]
  }

  /// モデル候補をキャッシュへ書き戻す。`agy models` 由来の近似は、実接続由来の正本（現在モデルあり）を上書きしない。
  @discardableResult
  func commitModelCache(
    kind: HarnessAgentKind,
    choice: HarnessModelChoice,
    origin: HarnessModelCacheOrigin
  ) -> HarnessModelCacheCommitResult {
    guard !choice.configId.isEmpty else { return .failed }
    if origin == .cliModels, let existing = modelCaches[kind], existing.isAuthoritative {
      return .preservedAuthoritative
    }
    guard store?.updateModelCache(kind: kind, choice: choice) != false else { return .failed }
    modelCaches[kind] = choice
    return .saved
  }

  /// 稼働中の会話が報告したモデル候補をキャッシュへ反映する。
  func recordSessionModelChoice(_ choice: HarnessModelChoice, for kind: HarnessAgentKind) {
    modelCaches[kind] = choice
    onModelCacheUpdated?(kind, choice)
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
      onModelChoiceUpdated: makeModelCacheCallback(forward: options.onModelChoiceUpdated),
      onUsageSignal: makeUsageSignalCallback(forward: options.onUsageSignal)
    )
    let hub = try HarnessHub.makeNew(wiredOptions)
    wireRuntimeServices(hub: hub, workspaceId: options.workspaceId)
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
    let wiredOptions = HarnessHubResumeOptions(
      model: options.model,
      adapterLauncher: options.adapterLauncher,
      contextProvider: resolvedProvider,
      contextWorkspaceId: options.contextWorkspaceId,
      contextWorkspaceRootPath: options.contextWorkspaceRootPath,
      store: options.store ?? store,
      relayBinaryPath: options.relayBinaryPath,
      processTiming: options.processTiming,
      cancelGrace: options.cancelGrace,
      onModelChoiceUpdated: makeModelCacheCallback(forward: options.onModelChoiceUpdated),
      onFatal: options.onFatal,
      onUsageSignal: makeUsageSignalCallback(forward: options.onUsageSignal)
    )
    let hub = try HarnessHub.makeResumed(saved: saved, options: wiredOptions)
    wireRuntimeServices(hub: hub, workspaceId: options.contextWorkspaceId ?? saved.workspaceId)
    return try await registerAndOpen(hub: hub, id: canonicalId) {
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
    hub.emitRootQuotaConnectedSignalIfSupported()
    return hub
  }

  private func wireFatalShutdown(hub: HarnessHub, id: String) {
    hub.onFatalShutdownStarted = { [weak self, weak hub] task in
      guard let self, let hub else { return }
      switch self.entries[id] {
      case .starting(let current) where current === hub,
        .active(let current) where current === hub:
        self.entries[id] = .stopping(hub: hub, task: task)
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

extension HarnessHubRegistry {
  /// アプリ共有の使用量・モデル候補へ届く口を会話へ結線する。`ListModels` は会話が属する workspace の設定で動く。
  private func wireRuntimeServices(hub: HarnessHub, workspaceId: UUID) {
    hub.agyQuotaVerifier = { [weak self] model in
      await self?.agyQuotaVerifier?(model) ?? .inconclusive
    }
    hub.listModelsProvider = { [weak self, weak hub] input in
      guard let self, let hub, let provider = self.listModelsProvider else {
        throw HarnessHubError.toolRejected(
          message: HarnessMessages.listModelsUnavailableError, reason: nil)
      }
      return try await provider(input, workspaceId, hub)
    }
    hub.fallbackLaunchContextProvider = { [weak self] in
      self?.fallbackLaunchContextProvider?(workspaceId)
    }
    hub.onManualModelSelection = { [weak self] kind, model in
      self?.onManualModelSelection?(kind, model)
    }
    if let services = recoveryServicesProvider?(workspaceId) {
      hub.recoveryServices = services
    }
  }

  private func makeModelCacheCallback(
    forward: ((HarnessAgentKind, HarnessModelChoice) -> Void)?
  ) -> (HarnessAgentKind, HarnessModelChoice) -> Void {
    { [weak self] kind, choice in
      self?.recordSessionModelChoice(choice, for: kind)
      forward?(kind, choice)
    }
  }

  private func makeUsageSignalCallback(
    forward: ((HarnessUsageSignal) -> Void)?
  ) -> (HarnessUsageSignal) -> Void {
    { [weak self] signal in
      self?.onUsageSignal?(signal)
      forward?(signal)
    }
  }
}
