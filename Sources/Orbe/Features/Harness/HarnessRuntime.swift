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
  /// 未接続の CLI のモデル候補取得（アプリ全体で共有）。
  nonisolated let modelProbeStore: HarnessModelProbeStore
  /// workspace の実効設定（workspace が無ければグローバル）。`ListModels` を呼び出し元の設定で動かす。
  var effectiveSettingsForWorkspace: @MainActor (UUID) -> EffectiveSettings = { _ in
    EffectiveSettings(SettingsLayer())
  }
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
    modelProbeStore: HarnessModelProbeStore? = nil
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
    self.modelProbeStore =
      modelProbeStore
      ?? HarnessModelProbeStore(
        provider: HarnessModelProbeProviderFactory.make(adapterResolver: adapterResolver))
    wireUsageStore()
    wireModelProbeStore()
  }

  /// アダプタの導入・更新・削除・カスタムコマンド変更を、使用量とモデル候補の取得へ一括で伝える。
  func invalidateAdapterConfiguration(for kind: HarnessAgentKind) {
    usageStore.invalidateAdapterConfiguration(for: kind)
    modelProbeStore.invalidateAdapterConfiguration(for: kind)
  }

  /// 使用量・モデル候補の取得口が参照するカスタムアダプタコマンド（既定の workspace）を差し替える。
  func setCustomAdapterCommandProvider(
    _ provider: @escaping @MainActor (HarnessAgentKind) -> String?
  ) {
    usageStore.customAdapterCommandProvider = provider
    modelProbeStore.customAdapterCommandProvider = provider
  }

  /// 使用量・モデル候補の両ストアへアダプタ変異中判定を、使用量ストアへライブ接続の貸し出しを、
  /// 会話レジストリへ使用量通知・`agy` 裏取りの受け口を結線する。
  private func wireUsageStore() {
    let hubRegistry = self.hubRegistry
    let usageStore = self.usageStore
    usageStore.liveQuotaConnection = { [weak hubRegistry] kind in
      hubRegistry?.activeQuotaCapableConnection(for: kind)
    }
    let isAdapterMutating: @MainActor (HarnessAgentKind) -> Bool = { [weak self] kind in
      self?.isAdapterMutating(kind) ?? false
    }
    usageStore.isAdapterMutating = isAdapterMutating
    modelProbeStore.isAdapterMutating = isAdapterMutating
    hubRegistry.onUsageSignal = { [weak usageStore] signal in
      usageStore?.handleSignal(signal)
    }
    hubRegistry.agyQuotaVerifier = { [weak usageStore] model in
      await usageStore?.verifyAgyQuotaExhaustion(forModel: model) ?? .inconclusive
    }
  }

  /// アダプタの導入・更新・削除が進行中か（一時プローブの起動を見送る）。
  private func isAdapterMutating(_ kind: HarnessAgentKind) -> Bool {
    adapterManager.isMutating(kind: kind) || adapterCoordinator.isOperationActive(for: kind)
  }

  /// モデル候補ストアへ候補の参照・書き戻し口を、会話レジストリへ候補の更新通知と `ListModels` の応答口を結線する。
  private func wireModelProbeStore() {
    let hubRegistry = self.hubRegistry
    let modelProbeStore = self.modelProbeStore
    modelProbeStore.liveModelChoice = { [weak hubRegistry] kind in
      hubRegistry?.liveModelChoice(for: kind)
    }
    modelProbeStore.cachedModelChoice = { [weak hubRegistry] kind in
      hubRegistry?.cachedModelChoice(for: kind)
    }
    modelProbeStore.commitModelCache = { [weak hubRegistry] kind, choice, origin in
      hubRegistry?.commitModelCache(kind: kind, choice: choice, origin: origin) ?? .failed
    }
    hubRegistry.onModelCacheUpdated = { [weak modelProbeStore] kind, choice in
      guard !choice.options.isEmpty else { return }
      modelProbeStore?.clearFailure(for: kind)
    }
    hubRegistry.listModelsProvider = { [weak self] input, workspaceId, hub in
      guard let self else { throw HarnessHubError.hubClosed }
      return try await self.listModels(input, workspaceId: workspaceId, currentHub: hub)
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
      modelProbeStore: modelProbeStore
    )
  }

  var isTerminating: Bool {
    hubRegistry.isTerminating || adapterCoordinator.isTerminating
  }

  var needsDeferredShutdown: Bool {
    hubRegistry.hasAnyLiveEntries || adapterManager.hasActiveTasks
      || adapterCoordinator.hasPendingWork || usageStore.hasActiveProbes
      || modelProbeStore.hasActiveProbes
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
    modelProbeStore.markTerminating()
  }

  @discardableResult
  func beginShutdownAll() -> Task<Void, Never> {
    markTerminating()
    let hubTask = hubRegistry.beginShutdownAll()
    let coordinator = adapterCoordinator
    let usageStore = self.usageStore
    let modelProbeStore = self.modelProbeStore
    return Task { @MainActor in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await hubTask.value }
        group.addTask { @MainActor in await coordinator.cancelAllAndWait() }
        group.addTask { @MainActor in await usageStore.cancelAllAndWait() }
        group.addTask { @MainActor in await modelProbeStore.cancelAllAndWait() }
      }
    }
  }

  func finalizeForTermination() {
    markTerminating()
    hubRegistry.forceImmediateShutdownForExit()
    usageStore.forceImmediateShutdownForExit()
    modelProbeStore.forceImmediateShutdownForExit()
    conversationStore.close()
    configStore.close()
  }

  /// `ListModels` の応答。対象 CLI のモデル候補（`refresh` なら全件、そうでなければ未取得の CLI だけ）と
  /// 利用枠（`refresh` なら強制、そうでなければ期限切れのみ）を並行して取り直してから組み立てる。
  /// CLI ごとの取得失敗は全体を落とさず、その CLI の `fetchError` に収める。
  func listModels(
    _ input: HarnessListModelsInput,
    workspaceId: UUID,
    currentHub: HarnessHub?
  ) async throws -> String {
    let settings = effectiveSettingsForWorkspace(workspaceId)
    let targets = input.cli.map { [$0] } ?? HarnessAgentKind.allCases
    let before = modelCatalog(settings: settings, currentHub: currentHub)
    let availableTargets = targets.filter { before.entry(for: $0).isAdapterAvailable }
    let probeKinds = availableTargets.filter {
      input.refresh || before.entry(for: $0).optionSource == .none
    }
    let commands = Dictionary(
      uniqueKeysWithValues: availableTargets.map {
        ($0, settings[SettingKeys.harnessAdapterCommand(for: $0)])
      })
    let usageTask =
      input.refresh
      ? usageStore.refresh(kinds: availableTargets, force: true, customAdapterCommands: commands)
      : usageStore.refreshIfStale(kinds: availableTargets, customAdapterCommands: commands)
    let modelProbeStore = self.modelProbeStore
    var fetchErrors: [HarnessAgentKind: String] = [:]
    await withTaskGroup(of: (HarnessAgentKind, String?)?.self) { group in
      for kind in probeKinds {
        let command = commands[kind] ?? nil
        group.addTask { @MainActor in
          let result = await modelProbeStore.fetchModels(
            for: kind, customAdapterCommand: .some(command), force: input.refresh)
          if case .failed(let message) = result { return (kind, message) }
          return (kind, nil)
        }
      }
      if let usageTask {
        group.addTask { @MainActor in
          _ = try? await HarnessTaskWait.value(of: usageTask)
          return nil
        }
      }
      for await item in group {
        if case let (kind, message?)? = item { fetchErrors[kind] = message }
      }
    }
    try Task.checkCancellation()
    let report = HarnessListModelsReport(
      targets: targets,
      catalog: modelCatalog(settings: settings, currentHub: currentHub),
      quotas: usageStore.quota(for:),
      fetchErrors: fetchErrors,
      now: usageStore.now())
    return try report.encodedJSON()
  }
}
